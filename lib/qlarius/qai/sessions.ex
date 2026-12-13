defmodule Qlarius.Qai.Sessions do
  @moduledoc """
  Qai chat session lifecycle: fleeting by default, preserve opt-in for web
  multi-chat sessions, and a dedicated rolling-window thread for Messages.

  Every session-touching write (create, message append, rename) restarts the
  fleet clock unless the session is preserved or a Messages channel session.
  Messages sessions live permanently as a single container per MeFile while
  their individual turns auto-fleet after the user's configured retention
  window (14 days by default).
  """

  import Ecto.Query

  alias Qlarius.Qai.{Message, Session, TagPolicy}
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile

  @fleeting_hours 24
  @messages_retention_days 14

  def fleeting_hours do
    Application.get_env(:qlarius, :qai, [])
    |> Keyword.get(:fleeting_hours, @fleeting_hours)
  end

  def fleeting_hours(%MeFile{qai_chat_fleet_after_hours: hours})
      when is_integer(hours) and hours > 0,
      do: hours

  def fleeting_hours(_), do: fleeting_hours()

  def messages_retention_days do
    Application.get_env(:qlarius, :qai, [])
    |> Keyword.get(:messages_retention_days, @messages_retention_days)
  end

  def messages_retention_days(%MeFile{qai_messages_fleet_after_days: days})
      when is_integer(days) and days > 0,
      do: days

  def messages_retention_days(_), do: messages_retention_days()

  ## Sessions

  def create_session(me_file_id, attrs \\ %{}) do
    attrs = Map.new(attrs)
    channel = Map.get(attrs, :channel) || Map.get(attrs, "channel") || "web"
    fleet_hours = Map.get(attrs, :fleet_after_hours) || fleeting_hours()

    attrs =
      attrs
      |> Map.delete(:fleet_after_hours)
      |> Map.put(:me_file_id, me_file_id)
      |> Map.put(:channel, channel)
      |> maybe_put_default_expiry(channel, fleet_hours)

    %Session{}
    |> Session.changeset(attrs)
    |> Repo.insert()
  end

  @doc "Fetches a live (non-expired) session scoped to the MeFile, or nil."
  def get_session(id, me_file_id) do
    live_sessions(me_file_id)
    |> where([s], s.id == ^id)
    |> Repo.one()
    |> TagPolicy.protect_title()
  end

  @doc "Lists live web multi-chat sessions (excludes the pinned Messages thread)."
  def list_sessions(me_file_id) do
    topics = TagPolicy.private_topics()

    live_sessions(me_file_id)
    |> where([s], s.channel == "web")
    |> order_by([s], desc: s.updated_at, desc: s.id)
    |> Repo.all()
    |> Enum.map(&TagPolicy.protect_title(&1, topics))
  end

  def get_messages_session(me_file_id) do
    Session
    |> where([s], s.me_file_id == ^me_file_id and s.channel == "messages")
    |> order_by([s], asc: s.id)
    |> limit(1)
    |> Repo.one()
  end

  def get_or_create_messages_session(me_file_id) do
    case get_messages_session(me_file_id) do
      %Session{} = session ->
        {:ok, session}

      nil ->
        create_session(me_file_id, %{channel: "messages", title: "Messages"})
    end
  end

  def clear_messages_session(me_file_id) do
    case get_messages_session(me_file_id) do
      nil ->
        0

      %Session{id: session_id} ->
        refs =
          Message
          |> where([m], m.qai_session_id == ^session_id)
          |> select([m], {m.id, m.external_id})
          |> Repo.all()

        {count, _} =
          Message
          |> where([m], m.qai_session_id == ^session_id)
          |> Repo.delete_all()

        purge_inbound_oban_jobs_for_messages(refs)
        count
    end
  end

  @doc "Restarts the fleet clock (no-op for preserved or messages-channel sessions)."
  def touch_session(session, opts \\ [])

  def touch_session(%Session{channel: "messages"} = session, _opts) do
    session
    |> Ecto.Changeset.change(updated_at: now())
    |> Repo.update()
  end

  def touch_session(%Session{expires_at: nil} = session, _opts), do: {:ok, session}

  def touch_session(%Session{} = session, opts) do
    hours = Keyword.get(opts, :fleet_after_hours) || fleeting_hours()

    session
    |> Session.changeset(%{expires_at: next_expiry(hours)})
    |> Repo.update()
  end

  @doc "Opts the session out of fleeting; it persists until deleted."
  def preserve_session(%Session{channel: "messages"} = session), do: {:ok, session}

  def preserve_session(%Session{} = session) do
    session
    |> Session.changeset(%{expires_at: nil, preserved_at: now()})
    |> Repo.update()
  end

  @doc "Returns a preserved session to fleeting with a fresh clock."
  def fleet_session(session, opts \\ [])

  def fleet_session(%Session{channel: "messages"} = session, _opts), do: {:ok, session}

  def fleet_session(%Session{} = session, opts) do
    hours = Keyword.get(opts, :fleet_after_hours) || fleeting_hours()

    session
    |> Session.changeset(%{expires_at: next_expiry(hours), preserved_at: nil})
    |> Repo.update()
  end

  def set_title(%Session{} = session, title) do
    session
    |> Session.changeset(%{title: title})
    |> Repo.update()
  end

  def delete_session(%Session{} = session), do: Repo.delete(session)

  ## Messages

  @doc """
  Appends a turn and restarts the session's fleet clock. Assistant messages
  start empty (`content` defaults to "") and are finalized when the stream
  ends via `finalize_message/3`.
  """
  def add_message(%Session{} = session, role, content \\ "", opts \\ []) do
    attrs =
      %{
        qai_session_id: session.id,
        role: role,
        content: content,
        model: Keyword.get(opts, :model),
        external_id: Keyword.get(opts, :external_id),
        delivery_status: Keyword.get(opts, :delivery_status),
        metadata: TagPolicy.stamp(Keyword.get(opts, :metadata) || %{})
      }
      |> maybe_put(:usage, Keyword.get(opts, :usage))

    %Message{}
    |> Message.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, message} ->
        {:ok, _} = touch_session(session, Keyword.take(opts, [:fleet_after_hours]))
        {:ok, message}

      error ->
        error
    end
  end

  def message_exists_by_external_id?(nil), do: false

  def message_exists_by_external_id?(external_id) when is_binary(external_id) do
    Message
    |> where([m], m.external_id == ^external_id)
    |> Repo.exists?()
  end

  def get_message_by_external_id(nil), do: nil

  def get_message_by_external_id(external_id) when is_binary(external_id) do
    Message
    |> where([m], m.external_id == ^external_id)
    |> order_by([m], asc: m.id)
    |> limit(1)
    |> Repo.one()
  end

  def get_message_with_session(id) when is_integer(id) do
    Message
    |> where([m], m.id == ^id)
    |> preload(:session)
    |> Repo.one()
  end

  def get_message_with_session(_), do: nil

  @doc """
  True when an assistant message was already persisted in `session_id` after
  `user_message_id`. Used on Oban retry so a crashed turn finishes and sends a
  reply instead of silently returning `:ok` on duplicate `external_id`.
  """
  def has_assistant_reply_after?(session_id, user_message_id)
      when is_integer(session_id) and is_integer(user_message_id) do
    Message
    |> where(
      [m],
      m.qai_session_id == ^session_id and m.role == "assistant" and m.id > ^user_message_id
    )
    |> Repo.exists?()
  end

  def has_assistant_reply_after?(_, _), do: false

  def update_delivery_status(external_id, status)
      when is_binary(external_id) and is_binary(status) do
    case Repo.get_by(Message, external_id: external_id) do
      nil ->
        {:error, :not_found}

      message ->
        message
        |> Message.changeset(%{delivery_status: status})
        |> Repo.update()
    end
  end

  @doc """
  Writes the streamed content once at stream end; `stopped: true` if cut off.
  `:usage` (provider token counts) and `:model` (the id that actually served
  the turn) are recorded when the stream completed normally.
  """
  def finalize_message(%Message{} = message, content, opts \\ []) do
    attrs =
      %{content: content, stopped: Keyword.get(opts, :stopped, false)}
      |> maybe_put(:usage, Keyword.get(opts, :usage))
      |> maybe_put(:model, Keyword.get(opts, :model))

    message
    |> Message.changeset(attrs)
    |> Repo.update()
  end

  defp maybe_put(attrs, _key, nil), do: attrs
  defp maybe_put(attrs, key, value), do: Map.put(attrs, key, value)

  def list_messages(session_id) do
    Message
    |> where([m], m.qai_session_id == ^session_id)
    |> order_by([m], asc: m.id)
    |> Repo.all()
    |> TagPolicy.protect_messages()
  end

  def list_recent_messages(session_id, limit \\ 24) do
    Message
    |> where([m], m.qai_session_id == ^session_id)
    |> order_by([m], desc: m.id)
    |> limit(^limit)
    |> Repo.all()
    |> Enum.reverse()
    |> TagPolicy.protect_messages()
  end

  @doc "Deletes the trailing assistant message (regenerate). Returns :ok either way."
  def delete_last_assistant_message(session_id) do
    Message
    |> where([m], m.qai_session_id == ^session_id and m.role == "assistant")
    |> order_by([m], desc: m.id)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil -> :ok
      message -> with {:ok, _} <- Repo.delete(message), do: :ok
    end
  end

  ## Sweep

  @doc """
  Hard-deletes every expired web session; messages go with them via the FK
  cascade. Messages-channel sessions are retained while old turns are pruned
  by `prune_expired_messages_channel/1`.
  """
  def sweep_expired(now \\ nil) do
    now = now || now()

    {count, _} =
      Session
      |> where([s], s.channel == "web" and not is_nil(s.expires_at) and s.expires_at <= ^now)
      |> Repo.delete_all()

    count
  end

  @doc """
  Prunes individual `qai_messages` rows on `"messages"` channel sessions that
  are older than each MeFile's configured `qai_messages_fleet_after_days` window.
  """
  def prune_expired_messages_channel(now \\ nil) do
    now = now || now()

    sessions_with_days =
      from(s in Session,
        join: mf in MeFile,
        on: mf.id == s.me_file_id,
        where: s.channel == "messages",
        select: {s.id, coalesce(mf.qai_messages_fleet_after_days, ^messages_retention_days())}
      )
      |> Repo.all()

    Enum.reduce(sessions_with_days, 0, fn {session_id, days}, acc ->
      cutoff = DateTime.add(now, -days * 86_400, :second)

      refs =
        Message
        |> where([m], m.qai_session_id == ^session_id and m.inserted_at <= ^cutoff)
        |> select([m], {m.id, m.external_id})
        |> Repo.all()

      {deleted, _} =
        Message
        |> where([m], m.qai_session_id == ^session_id and m.inserted_at <= ^cutoff)
        |> Repo.delete_all()

      purge_inbound_oban_jobs_for_messages(refs)
      acc + deleted
    end)
  end

  @doc """
  Deletes finished `ProcessQaiInboundMessageWorker` Oban job rows that belong to
  the given `{message_id, external_id}` tuples (called on `FORGET` and during
  per-user retention pruning so message references do not linger in `oban_jobs`).
  """
  def purge_inbound_oban_jobs_for_messages([]), do: 0

  def purge_inbound_oban_jobs_for_messages(refs) when is_list(refs) do
    worker = "Elixir.Qlarius.Jobs.ProcessQaiInboundMessageWorker"
    finished_states = ["completed", "discarded", "cancelled"]

    msg_ids =
      refs
      |> Enum.map(fn {id, _ext} -> to_string(id) end)
      |> Enum.uniq()

    ext_ids =
      refs
      |> Enum.map(fn {_id, ext} -> ext end)
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    deleted_by_msg =
      if msg_ids != [] do
        {n, _} =
          from(j in "oban_jobs",
            where:
              j.worker == ^worker and
                j.state in ^finished_states and
                fragment("?->>'message_id' = ANY(?)", j.args, ^msg_ids)
          )
          |> Repo.delete_all()

        n
      else
        0
      end

    deleted_by_ext =
      if ext_ids != [] do
        {n, _} =
          from(j in "oban_jobs",
            where:
              j.worker == ^worker and
                j.state in ^finished_states and
                fragment("?->>'external_id' = ANY(?)", j.args, ^ext_ids)
          )
          |> Repo.delete_all()

        n
      else
        0
      end

    deleted_by_msg + deleted_by_ext
  end

  @doc """
  Deletes completed/discarded/cancelled `ProcessQaiInboundMessageWorker` Oban
  jobs older than `max_age_hours` (default 24h) so inbound job args never sit
  in `oban_jobs` for Oban Pruner's 7-day window.
  """
  def purge_expired_inbound_oban_jobs(now \\ nil, max_age_hours \\ 24) do
    now = now || now()
    cutoff = DateTime.add(now, -max_age_hours * 3600, :second)
    worker = "Elixir.Qlarius.Jobs.ProcessQaiInboundMessageWorker"
    finished_states = ["completed", "discarded", "cancelled"]

    {deleted, _} =
      from(j in "oban_jobs",
        where:
          j.worker == ^worker and
            j.state in ^finished_states and
            j.inserted_at <= ^cutoff
      )
      |> Repo.delete_all()

    deleted
  end

  defp maybe_put_default_expiry(attrs, "messages", _fleet_hours) do
    Map.put(attrs, :expires_at, nil)
  end

  defp maybe_put_default_expiry(attrs, _channel, fleet_hours) do
    Map.put_new(attrs, :expires_at, next_expiry(fleet_hours))
  end

  defp live_sessions(me_file_id) do
    now = now()

    Session
    |> where([s], s.me_file_id == ^me_file_id)
    |> where([s], is_nil(s.expires_at) or s.expires_at > ^now)
  end

  defp next_expiry(hours), do: DateTime.add(now(), hours * 3600, :second)

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
