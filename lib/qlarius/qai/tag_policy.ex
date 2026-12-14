defmodule Qlarius.Qai.TagPolicy do
  import Ecto.Query

  alias Qlarius.Accounts.Acknowledgements
  alias Qlarius.MeCP.Grants
  alias Qlarius.Qai.TagIntegrity
  alias Qlarius.Repo
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.YouData.TraitSearch

  @handoff_prefix "Please review this tag in "

  def check(_me_file_id, %{sensitivity_score: 0}), do: :ok

  # Keep Personal proposals in Builder before the notice, even though only
  # Very personal traits trigger the notice there.
  def check(me_file_id, %{id: id, sensitivity_score: 1}) do
    if Acknowledgements.notice_seen?(me_file_id), do: :ok, else: {:builder, id}
  end

  def check(_me_file_id, %{id: id}), do: {:builder, id}

  # Unsolicited follow-ups must not start a sensitive answer in chat.
  def proactive_max_score(me_file_id) do
    if Acknowledgements.notice_seen?(me_file_id), do: 1, else: 0
  end

  # Old prose may paraphrase a value without naming its trait. Keep saved
  # conversations, but never send prior turns or their title back to a
  # provider after the set of excluded topics changes.
  def stamp(metadata) do
    ids =
      Repo.all(
        from t in Trait,
          where: is_nil(t.parent_trait_id) and t.sensitivity_score == 2,
          select: t.id
      )

    case fingerprint(ids) do
      nil -> metadata
      version -> Map.put(metadata, "topic_policy", version)
    end
  end

  defp fingerprint([]), do: nil

  defp fingerprint(ids) do
    :crypto.hash(:sha256, Enum.sort(ids) |> :erlang.term_to_binary())
    |> Base.url_encode64(padding: false)
  end

  # A generated reply can paraphrase the capsule. Keep that turn bound to
  # its connection, including when another connection replaces a revoked one.
  def reply_context(nil), do: %{}

  def reply_context(grant) do
    if Grants.scope(grant).include_very_personal,
      do: %{"very_personal_grant_id" => grant.id},
      else: %{}
  end

  def for_model(messages, context \\ %{}) do
    Enum.reject(messages, fn msg ->
      bound_id = msg.metadata["very_personal_grant_id"]

      (is_integer(bound_id) and bound_id != context["very_personal_grant_id"]) or
        msg.metadata["stale_topic_policy"] == true or
        is_integer(msg.metadata["builder_trait_id"]) or
        msg.metadata["kind"] == "builder_handoff" or
        (msg.role == "assistant" and is_binary(msg.content) and
           String.starts_with?(msg.content, @handoff_prefix))
    end)
  end

  # Existing titles and turns are plain text, not foreign keys. Match literal
  # topic names locally, without fetching the person's answers. An answer
  # alone ("Yes", for example) doesn't identify a topic.
  def private_topics do
    from(t in Trait,
      where: is_nil(t.parent_trait_id) and t.sensitivity_score == 2,
      order_by: [desc: fragment("length(?)", t.trait_name), asc: t.id],
      select: {t.id, t.trait_name}
    )
    |> Repo.all()
    |> Enum.map(fn {id, name} ->
      {id, Regex.compile!("(?<!\\w)" <> Regex.escape(name) <> "(?!\\w)", "iu")}
    end)
  end

  def mentioned_topic(text, topics \\ private_topics())
  def mentioned_topic(nil, _topics), do: nil

  def mentioned_topic(text, topics) do
    Enum.find_value(topics, fn {id, pattern} -> if Regex.match?(pattern, text), do: id end)
  end

  def protect_messages([]), do: []

  def protect_messages(messages) do
    topics = private_topics()
    version = fingerprint(Enum.map(topics, &elem(&1, 0)))

    Enum.map(messages, fn message ->
      metadata = message.metadata || %{}

      case mentioned_topic(message.content, topics) do
        nil ->
          if metadata["topic_policy"] == version do
            message
          else
            %{message | metadata: Map.put(metadata, "stale_topic_policy", true)}
          end

        id ->
          %{
            message
            | content: "Tag handled in MeFile Builder.",
              metadata: Map.put(metadata, "builder_trait_id", id)
          }
      end
    end)
  end

  def protect_reply(text, style) do
    case mentioned_topic(text) do
      nil -> text
      id -> handoff(id, style)
    end
  end

  def protect_title(session, topics \\ private_topics())
  def protect_title(nil, _topics), do: nil

  def protect_title(session, topics) do
    if mentioned_topic(session.title, topics), do: %{session | title: nil}, else: session
  end

  def handoff(id, style \\ :absolute) do
    link = TagIntegrity.trait_builder_url(id, style)

    case style do
      :absolute -> @handoff_prefix <> "MeFile Builder.\n#{link}"
      :relative -> @handoff_prefix <> "[MeFile Builder](#{link})."
    end
  end

  # Match MeCP's trait_id precedence and effective parent resolution, including
  # requests that name a child rather than the topic.
  def effective_parent(%{"trait_id" => id}) when is_integer(id) do
    parent_for(from t in Trait, where: t.id == ^id)
  end

  def effective_parent(%{"trait" => name}) when is_binary(name) and name != "" do
    parent_for(
      from t in Trait,
        where: t.is_active == true and ilike(t.trait_name, ^String.trim(name)),
        order_by: [asc: fragment("? IS NOT NULL", t.parent_trait_id), asc: t.id],
        limit: 1
    )
  end

  def effective_parent(_), do: nil

  defp parent_for(query) do
    Repo.one(
      from t in query,
        join: p in Trait,
        on: p.id == coalesce(t.parent_trait_id, t.id),
        select: p
    )
  end

  # MeCP search records observed gaps as it runs. An exact-name check alone
  # misses searches by keyword, alias or partial answer.
  def search_handoff(me_file_id, grant, query) do
    with false <- Acknowledgements.notice_seen?(me_file_id),
         {:ok, tokens} <- TraitSearch.tokenize(query) do
      ranked = TraitSearch.rank(tokens)
      allowed = Grants.allowed_trait_ids(grant, Enum.map(ranked, & &1.trait_id))

      candidates =
        ranked
        |> Enum.filter(&MapSet.member?(allowed, &1.trait_id))
        |> Enum.take(10)
        |> Enum.filter(&(&1.score >= 2))
        |> Enum.map(& &1.trait_id)

      sensitive =
        Repo.all(
          from t in Trait, where: t.id in ^candidates and t.sensitivity_score > 0, select: t.id
        )

      Enum.find(candidates, &(&1 in sensitive))
    else
      _ -> nil
    end
  end

  def skip_only?([value]) when is_binary(value),
    do: String.downcase(String.trim(value)) in ["skip", "prefer not to say"]

  def skip_only?(_), do: false
end
