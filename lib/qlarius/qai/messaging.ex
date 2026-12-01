defmodule Qlarius.Qai.Messaging do
  @moduledoc """
  Core context for Qai's headless Messages concierge (iMessage with RCS/SMS
  fallback). Manages provider adapter dispatch, phone/QR handoff helpers,
  per-MeFile connection state, proxy-aware phone routing, and PubSub topics.
  """

  import Ecto.Query

  alias Qlarius.Accounts.User
  alias Qlarius.Auth
  alias Qlarius.Qai.Messaging.Adapters.{Local, Sendblue}
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile

  @default_intro_text "Yo Qai"
  @default_daily_proactive_limit 180
  @default_daily_llm_turn_limit 20
  @default_messages_max_tokens 300

  ## Configuration & Handoff Helpers

  def config(key, default \\ nil) do
    Application.get_env(:qlarius, :qai_messaging, [])
    |> Keyword.get(key, default)
  end

  def messages_tier do
    case config(:messages_tier, :frontier) do
      tier when tier in [:cheap, :frontier] -> tier
      _ -> :frontier
    end
  end

  def messages_max_tokens do
    case config(:messages_max_tokens, @default_messages_max_tokens) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_messages_max_tokens
    end
  end

  def daily_llm_turn_limit do
    case config(:daily_llm_turn_limit, @default_daily_llm_turn_limit) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_daily_llm_turn_limit
    end
  end

  def adapter do
    config(:adapter, Local)
  end

  def adapter_for("sendblue"), do: {:ok, Sendblue}

  def adapter_for("local") do
    if adapter() == Local and config(:allow_local_webhooks, false) == true do
      {:ok, Local}
    else
      {:error, :unknown_provider}
    end
  end

  def adapter_for(_), do: {:error, :unknown_provider}

  def phone_number do
    case config(:phone_number) do
      phone when is_binary(phone) and phone != "" -> phone
      _ -> nil
    end
  end

  def configured? do
    has_phone? = is_binary(phone_number())

    case adapter() do
      Sendblue ->
        has_phone? and
          config(:sendblue_api_key_id) not in [nil, ""] and
          config(:sendblue_api_secret) not in [nil, ""]

      _ ->
        has_phone?
    end
  end

  def formatted_phone_number(phone \\ phone_number())
  def formatted_phone_number(nil), do: ""

  def formatted_phone_number(phone) when is_binary(phone) do
    digits = String.replace(phone, ~r/\D/, "")

    case digits do
      <<"1", area::binary-size(3), mid::binary-size(3), last::binary-size(4)>> ->
        "+1 #{area} #{mid} #{last}"

      <<area::binary-size(3), mid::binary-size(3), last::binary-size(4)>> ->
        "+1 #{area} #{mid} #{last}"

      _ ->
        phone
    end
  end

  def intro_text, do: @default_intro_text

  def sms_uri(platform \\ :apple, text \\ @default_intro_text) do
    case phone_number() do
      nil ->
        nil

      phone ->
        encoded = URI.encode(text)

        case platform do
          :android -> "sms:#{phone}?body=#{encoded}"
          _ -> "sms:#{phone}&body=#{encoded}"
        end
    end
  end

  def qr_svg(opts \\ []) do
    # Standard sms: URI scanned by iOS Camera opens Messages pre-addressed
    # with the intro body. Omit `viewbox: true` because EQRCode always includes
    # `viewBox` and `viewbox: true` strips explicit `width`/`height` attributes,
    # causing inline-flex containers to collapse the SVG to 0x0.
    case Keyword.get(opts, :uri) || sms_uri(:apple) do
      nil ->
        ""

      uri ->
        width = Keyword.get(opts, :width, 200)

        uri
        |> EQRCode.encode()
        |> EQRCode.svg(width: width, class: "block w-full h-full")
        |> String.replace(~r/\A<\?xml[^>]*>\s*/, "")
    end
  end

  def vcard_url do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}/qai/contact.vcf"
  end

  def daily_proactive_limit do
    config(:daily_proactive_limit, @default_daily_proactive_limit)
  end

  ## Proxy-Aware Resolution & Formatting

  @doc """
  Resolves an inbound E.164 phone number to the real `true_user`, their
  currently active persona (`active_user`, which may be an active proxy user
  or `true_user` itself), and that persona's `me_file`.
  """
  def resolve_active_target_for_phone(phone) when is_binary(phone) do
    case Auth.get_user_by_phone(phone) do
      nil ->
        :not_found

      %User{} = true_user ->
        active_user =
          true_user
          |> User.active_proxy_user_or_self()
          |> Repo.preload(:me_file)

        case active_user.me_file do
          %MeFile{} = me_file ->
            {:ok,
             %{
               true_user: true_user,
               active_user: active_user,
               me_file: me_file,
               is_proxy?: active_user.id != true_user.id
             }}

          nil ->
            :not_found
        end
    end
  end

  def resolve_active_target_for_phone(_), do: :not_found

  @doc """
  Prepends a subtle `[Proxy: @alias]` prefix when Qai is replying or alerting
  on behalf of an active proxy user sharing the admin's phone thread.
  """
  def maybe_prefix_proxy(text, %User{id: true_id}, %User{id: active_id, alias: alias_name})
      when true_id != active_id and is_binary(alias_name) and alias_name != "" do
    "[Proxy: @#{alias_name}] #{text}"
  end

  def maybe_prefix_proxy(text, _true_user, _active_user), do: text

  ## PubSub Topics

  def me_file_topic(me_file_id), do: "qai_messaging:me_file:#{me_file_id}"
  def session_topic(session_id), do: "qai_messaging:session:#{session_id}"

  def subscribe_me_file(me_file_id) do
    Phoenix.PubSub.subscribe(Qlarius.PubSub, me_file_topic(me_file_id))
  end

  def subscribe_session(session_id) do
    Phoenix.PubSub.subscribe(Qlarius.PubSub, session_topic(session_id))
  end

  def broadcast_connection_updated(%Connection{} = connection) do
    Phoenix.PubSub.broadcast(
      Qlarius.PubSub,
      me_file_topic(connection.me_file_id),
      {:qai_connection_updated, connection}
    )
  end

  def broadcast_session_updated(session_id, message \\ nil) do
    Phoenix.PubSub.broadcast(
      Qlarius.PubSub,
      session_topic(session_id),
      {:qai_messages_updated, session_id, message}
    )
  end

  ## Connection Queries & Lifecycle (MeFile-scoped)

  def get_connection_by_me_file(me_file_id) when is_integer(me_file_id) do
    Repo.get_by(Connection, me_file_id: me_file_id)
  end

  def get_connection_by_me_file(_), do: nil

  def active_connection_for_me_file(me_file_id) when is_integer(me_file_id) do
    from(c in Connection, where: c.me_file_id == ^me_file_id and c.status == "active")
    |> Repo.one()
  end

  def active_connection_for_me_file(_), do: nil

  def connected?(%MeFile{id: me_file_id}), do: connected?(me_file_id)

  def connected?(me_file_id) when is_integer(me_file_id) do
    from(c in Connection, where: c.me_file_id == ^me_file_id and c.status == "active")
    |> Repo.exists?()
  end

  def connected?(_), do: false

  def upsert_connection(me_file_id, attrs \\ %{}) when is_integer(me_file_id) do
    now = now()

    case get_connection_by_me_file(me_file_id) do
      nil ->
        %Connection{}
        |> Connection.changeset(
          Map.merge(
            %{
              me_file_id: me_file_id,
              provider: adapter().provider_name(),
              status: "active",
              connected_at: now
            },
            attrs
          )
        )
        |> Repo.insert()
        |> tap_broadcast()

      %Connection{} = existing ->
        existing
        |> Connection.changeset(attrs)
        |> Repo.update()
        |> tap_broadcast()
    end
  end

  def update_connection(%Connection{} = connection, attrs) do
    connection
    |> Connection.changeset(attrs)
    |> Repo.update()
    |> tap_broadcast()
  end

  def pause_connection(%Connection{} = connection, until \\ nil) do
    update_connection(connection, %{status: "paused", paused_until: until})
  end

  def resume_connection(%Connection{} = connection) do
    update_connection(connection, %{
      status: "active",
      paused_until: nil,
      backoff_until: nil,
      consecutive_unanswered_alerts: 0
    })
  end

  def opt_out_connection(%Connection{} = connection) do
    update_connection(connection, %{
      status: "opted_out",
      paused_until: nil,
      pending_tag_proposal: nil
    })
  end

  def list_active_connections do
    from(c in Connection,
      where: c.status == "active",
      preload: [me_file: :user]
    )
    |> Repo.all()
  end

  ## Outbound Dispatch

  def send_message(to_number, content, opts \\ []) do
    adapter().send_message(to_number, content, opts)
  end

  def send_contact_card(to_number, opts \\ []) do
    url = Keyword.get(opts, :vcard_url) || vcard_url()
    adapter().send_contact_card(to_number, url, opts)
  end

  defp tap_broadcast({:ok, %Connection{} = conn} = result) do
    broadcast_connection_updated(conn)
    result
  end

  defp tap_broadcast(other), do: other

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
