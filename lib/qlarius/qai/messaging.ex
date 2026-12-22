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

  @default_intro_text "Yo Qai!"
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

  def handshake_bubble_delay_ms do
    config(:handshake_bubble_delay_ms, 600)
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
  Appends a subtle `[Proxy: @alias]` footer after a blank line when Qai is
  replying or alerting on behalf of an active proxy user sharing the admin's
  phone thread.
  """
  def maybe_prefix_proxy(text, %User{id: true_id}, %User{id: active_id, alias: alias_name})
      when is_binary(text) and true_id != active_id and is_binary(alias_name) and alias_name != "" do
    trimmed = String.trim_trailing(text)
    if trimmed == "", do: "[Proxy: @#{alias_name}]", else: "#{trimmed}\n\n[Proxy: @#{alias_name}]"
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
    Qlarius.Accounts.SignupEvents.record(:channel_opted_out, %{
      attempt_id: "connection:#{connection.id}",
      outcome: "opted_out",
      sign_in: "messaging"
    })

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

  @doc """
  Splits an outbound Messages reply containing internal Qadabra app links into:
    1. Up to 2 standalone short `https://` card bubbles (no proxy prefix or extra
       text) so Apple Messages / RCS replaces each bubble with a rich link card
       and hides the raw URL completely.
    2. The dialogue after the card, so words — not the link preview — are what
       the conversation list and push notification show. It says "above" once:
       a cue is added only when the text has none. Even a link-only reply gets a
       closing line. The proxy label is applied to this bubble.

  Replies with no internal app links are returned as a single-element list.
  """
  def prepare_outbound_messages(text, true_user, active_user) when is_binary(text) do
    {cleaned, urls} = extract_internal_app_links(text)
    urls = Enum.take(urls, 2)

    body = if urls == [], do: cleaned, else: with_above_cue(cleaned, hd(urls))

    text_bubbles =
      if body == "", do: [], else: [maybe_prefix_proxy(body, true_user, active_user)]

    urls ++ text_bubbles
  end

  def prepare_outbound_messages(other, _true_user, _active_user), do: [to_string(other || "")]

  defp with_above_cue(text, url) do
    text =
      Regex.replace(~r/\b((?:tap|click)\b[^.!?\n]*)\bbelow\b/i, text, "\\1above")

    cond do
      text == "" -> above_cue(url)
      text =~ ~r/\b(?:tap|click)\b[^.!?\n]*\babove\b/i -> text
      true -> text <> "\n\n" <> above_cue(url)
    end
  end

  defp above_cue(url) do
    case URI.parse(url).path do
      "/go/ads" -> "Tap above to see your ads."
      "/go/mefile" -> "Tap above to add your tags."
      "/go/trait/" <> _ -> "Tap above to add your tags."
      "/go/survey/" <> _ -> "Tap above to add your tags."
      "/go/warnings" -> "Tap above to review your tags."
      "/go/review" -> "Tap above to review your tags."
      "/go/signin/" <> _ -> "Tap above to sign in."
      "/go/connect" -> "Tap above to sign in."
      _ -> "Tap above to open it."
    end
  end

  @doc """
  Normalizes an internal Qadabra app URL (with or without `https://`) into its
  short canonical `/go/...` URL where applicable.
  """
  def shorten_internal_url(raw_url) when is_binary(raw_url) do
    trimmed = String.trim(raw_url)

    normalized =
      if String.starts_with?(trimmed, ["http://", "https://"]),
        do: trimmed,
        else: "https://#{trimmed}"

    case URI.parse(normalized) do
      %URI{host: host, path: path, query: query} when is_binary(host) and is_binary(path) ->
        short_path = shorten_internal_path(path, query)
        scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
        public_host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
        "#{scheme}://#{public_host}#{short_path}"

      _ ->
        normalized
    end
  end

  def send_message(to_number, content, opts \\ []) do
    adapter().send_message(to_number, content, opts)
  end

  def send_outbound_messages(to_number, messages, opts \\ []) when is_list(messages) do
    results =
      Enum.map(messages, fn msg ->
        send_message(to_number, msg, opts)
      end)

    case results do
      [first | _] -> first
      [] -> {:ok, %{external_id: nil, status: "skipped"}}
    end
  end

  def send_contact_card(to_number, opts \\ []) do
    url = Keyword.get(opts, :vcard_url) || vcard_url()
    adapter().send_contact_card(to_number, url, opts)
  end

  def send_typing_indicator(to_number, opts \\ []) do
    adapter().send_typing_indicator(to_number, opts)
  end

  defp extract_internal_app_links(text) do
    regex = internal_app_url_regex()

    raw_matches =
      Regex.scan(regex, text)
      |> Enum.map(&hd/1)

    case raw_matches do
      [] ->
        {String.trim(text), []}

      matches ->
        short_urls =
          matches
          |> Enum.map(fn raw ->
            {base, _punct} = split_trailing_url_punctuation(raw)
            shorten_internal_url(base)
          end)
          |> Enum.uniq()

        stripped =
          Regex.replace(regex, text, fn raw ->
            {_base, punct} = split_trailing_url_punctuation(raw)
            punct
          end)
          |> clean_stripped_url_prose()

        {stripped, short_urls}
    end
  end

  defp internal_app_url_regex do
    public_host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")

    hosts =
      ["qadabra.app", public_host]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()
      |> Enum.map_join("|", &Regex.escape/1)

    ~r/(?:https?:\/\/)?(?:www\.)?(?:#{hosts})\/[^\s)\]>]*/i
  end

  defp split_trailing_url_punctuation(url) do
    case Regex.run(~r/^(.*?)([.,!?;:]+)$/u, url) do
      [_, base, punct] -> {base, punct}
      _ -> {url, ""}
    end
  end

  defp shorten_internal_path("/me_file_builder", query) do
    params = URI.decode_query(query || "")

    cond do
      valid_positive_id?(params["trait_id"]) -> "/go/trait/#{String.trim(params["trait_id"])}"
      valid_positive_id?(params["survey_id"]) -> "/go/survey/#{String.trim(params["survey_id"])}"
      is_binary(query) and query != "" -> "/me_file_builder?#{query}"
      true -> "/go/mefile"
    end
  end

  defp shorten_internal_path("/me_file", query) do
    case URI.decode_query(query || "")["status"] do
      "red" -> "/go/warnings"
      "yellow" -> "/go/review"
      _ when is_binary(query) and query != "" -> "/me_file?#{query}"
      _ -> "/me_file"
    end
  end

  defp shorten_internal_path("/me_file/connectors", query) when query in [nil, ""],
    do: "/go/connectors"

  defp shorten_internal_path("/qai", query) when query in [nil, ""], do: "/go/qai"

  defp shorten_internal_path("/ads", query) when query in [nil, ""], do: "/go/ads"

  defp shorten_internal_path("/wallet", query) when query in [nil, ""], do: "/go/wallet"

  defp shorten_internal_path("/referrals", query) when query in [nil, ""], do: "/go/referrals"

  defp shorten_internal_path("/home", query) when query in [nil, ""], do: "/go/home"

  defp shorten_internal_path("/settings", query) do
    case URI.decode_query(query || "")["setting"] do
      "notifications" -> "/go/notifications"
      _ when is_binary(query) and query != "" -> "/settings?#{query}"
      _ -> "/settings"
    end
  end

  defp shorten_internal_path("/connect", query) when query in [nil, ""], do: "/go/connect"

  defp shorten_internal_path(path, query) do
    if is_binary(query) and query != "", do: "#{path}?#{query}", else: path
  end

  defp valid_positive_id?(val) when is_binary(val) do
    case Integer.parse(String.trim(val)) do
      {n, ""} when n > 0 -> true
      _ -> false
    end
  end

  defp valid_positive_id?(_), do: false

  defp clean_stripped_url_prose(text) do
    text
    # Remove empty parentheses left behind like "( )" or "(.)"
    |> String.replace(~r/\s*\(\s*[.,;:]?\s*\)/u, "")
    # Remove dangling "in the app: —" or "here: —" transitions
    |> String.replace(~r/:\s*(?=[—–-]\s)/u, " ")
    # Remove dangling trailing colon before end-of-line or period
    |> String.replace(~r/:\s*\./u, ".")
    |> String.replace(~r/:[ \t]*$/mu, "")
    # Collapse repeated spaces on each line and tidy space before punctuation
    |> String.split("\n")
    |> Enum.map(fn line ->
      line
      |> String.replace(~r/[ \t]{2,}/, " ")
      |> String.replace(~r/\s+([.,!?;:])/u, "\\1")
      |> String.trim()
    end)
    |> Enum.join("\n")
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
  end

  defp tap_broadcast({:ok, %Connection{} = conn} = result) do
    broadcast_connection_updated(conn)
    result
  end

  defp tap_broadcast(other), do: other

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
