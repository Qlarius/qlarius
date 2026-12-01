defmodule Qlarius.Qai.Messaging.Adapters.Sendblue do
  @moduledoc """
  Sendblue REST + webhook adapter for blue-bubble iMessage with automatic
  RCS/SMS fallback on Android.
  """

  @behaviour Qlarius.Qai.Messaging.Adapter

  require Logger

  @base_url "https://api.sendblue.com"
  @send_path "/api/send-message"
  @typing_path "/api/send-typing-indicator"

  @impl true
  def provider_name, do: "sendblue"

  @impl true
  def send_message(to_number, content, opts \\ []) when is_binary(to_number) do
    payload =
      %{
        number: to_number,
        content: content
      }
      |> maybe_put(:from_number, Keyword.get(opts, :from_number) || config(:phone_number))
      |> maybe_put(:media_url, Keyword.get(opts, :media_url))
      |> maybe_put(:status_callback, Keyword.get(opts, :status_callback) || status_callback_url())

    post_message(payload, opts)
  end

  @impl true
  def send_contact_card(to_number, vcard_url, opts \\ [])
      when is_binary(to_number) and is_binary(vcard_url) do
    payload =
      %{
        number: to_number,
        media_url: vcard_url
      }
      |> maybe_put(:content, Keyword.get(opts, :content))
      |> maybe_put(:from_number, Keyword.get(opts, :from_number) || config(:phone_number))
      |> maybe_put(:status_callback, Keyword.get(opts, :status_callback) || status_callback_url())

    post_message(payload, opts)
  end

  @impl true
  def send_typing_indicator(to_number, opts \\ []) when is_binary(to_number) do
    api_key = config(:sendblue_api_key_id)
    api_secret = config(:sendblue_api_secret)

    if api_key in [nil, ""] or api_secret in [nil, ""] do
      {:error, :sendblue_not_configured}
    else
      # Omit optional `state` / `max_duration_ms` so every Sendblue worker
      # firmware version accepts it; iMessage clears the "..." indicator
      # automatically as soon as the reply message is sent.
      payload =
        %{number: to_number}
        |> maybe_put(:from_number, Keyword.get(opts, :from_number) || config(:phone_number))

      req_opts =
        [
          url: @base_url <> @typing_path,
          headers: [
            {"sb-api-key-id", api_key},
            {"sb-api-secret-key", api_secret},
            {"content-type", "application/json"}
          ],
          json: payload,
          receive_timeout: 5_000
        ]
        |> Keyword.merge(config(:req_options, []))
        |> Keyword.merge(Keyword.get(opts, :req_options, []))

      case Req.post(req_opts) do
        {:ok, %Req.Response{status: status}} when status in 200..299 ->
          :ok

        {:ok, %Req.Response{status: status, body: body}} ->
          Logger.debug("Sendblue typing indicator ignored status=#{status} body=#{inspect(body)}")
          {:error, {:http_error, status, body}}

        {:error, reason} ->
          Logger.debug("Sendblue typing indicator failed: #{inspect(reason)}")
          {:error, reason}
      end
    end
  end

  @impl true
  def verify_webhook(conn, _raw_body) do
    expected = config(:sendblue_webhook_secret)

    if expected in [nil, ""] do
      Logger.error("Sendblue webhook rejected: sendblue_webhook_secret is not configured")
      {:error, :invalid_signature}
    else
      provided =
        Plug.Conn.get_req_header(conn, "sb-signing-secret")
        |> List.first() ||
          Plug.Conn.get_req_header(conn, "x-sendblue-secret")
          |> List.first() ||
          ""

      if byte_size(provided) == byte_size(expected) and
           Plug.Crypto.secure_compare(provided, expected) do
        :ok
      else
        {:error, :invalid_signature}
      end
    end
  end

  @impl true
  def parse_inbound(params) when is_map(params) do
    is_outbound = Map.get(params, "is_outbound") == true
    from_number = Map.get(params, "from_number") || Map.get(params, "number")
    content = Map.get(params, "content") || ""
    media_url = blank_to_nil(Map.get(params, "media_url"))

    cond do
      is_outbound ->
        {:error, :outbound_echo}

      from_number in [nil, ""] ->
        {:error, :missing_from_number}

      String.trim(content) == "" and is_nil(media_url) ->
        {:error, :empty_message}

      true ->
        external_id =
          blank_to_nil(Map.get(params, "message_handle")) ||
            fallback_external_id(params, from_number, content, media_url)

        {:ok,
         %{
           external_id: external_id,
           from_number: from_number,
           to_number: blank_to_nil(Map.get(params, "to_number")),
           content: content,
           media_url: media_url,
           provider: provider_name(),
           raw: params
         }}
    end
  end

  def parse_inbound(_), do: {:error, :invalid_payload}

  defp fallback_external_id(params, from_number, content, media_url) do
    timestamp =
      blank_to_nil(Map.get(params, "date_sent")) ||
        blank_to_nil(Map.get(params, "date_created"))

    if timestamp do
      to_number = blank_to_nil(Map.get(params, "to_number")) || ""

      digest =
        :crypto.hash(
          :sha256,
          "#{from_number}|#{to_number}|#{content}|#{media_url || ""}|#{timestamp}"
        )
        |> Base.encode16(case: :lower)
        |> binary_part(0, 32)

      "sendblue_fp_" <> digest
    else
      nil
    end
  end

  @impl true
  def parse_status(params) when is_map(params) do
    handle = blank_to_nil(Map.get(params, "message_handle"))
    status = blank_to_nil(Map.get(params, "status"))

    if handle && status do
      {:ok,
       %{
         external_id: handle,
         status: String.downcase(status),
         error_message: blank_to_nil(Map.get(params, "error_message")),
         raw: params
       }}
    else
      {:error, :invalid_status_payload}
    end
  end

  def parse_status(_), do: {:error, :invalid_status_payload}

  defp post_message(payload, opts) do
    api_key = config(:sendblue_api_key_id)
    api_secret = config(:sendblue_api_secret)

    if api_key in [nil, ""] or api_secret in [nil, ""] do
      {:error, :sendblue_not_configured}
    else
      req_opts =
        [
          url: @base_url <> @send_path,
          headers: [
            {"sb-api-key-id", api_key},
            {"sb-api-secret-key", api_secret},
            {"content-type", "application/json"}
          ],
          json: payload,
          receive_timeout: 15_000
        ]
        |> Keyword.merge(config(:req_options, []))
        |> Keyword.merge(Keyword.get(opts, :req_options, []))

      case Req.post(req_opts) do
        {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
          body = normalize_body(body)

          {:ok,
           %{
             external_id: blank_to_nil(body["message_handle"]),
             status: String.downcase(to_string(body["status"] || "queued"))
           }}

        {:ok, %Req.Response{status: status, body: body}} ->
          Logger.error("Sendblue API error status=#{status} body=#{inspect(body)}")
          {:error, {:http_error, status, body}}

        {:error, reason} ->
          Logger.error("Sendblue request failed: #{inspect(reason)}")
          {:error, reason}
      end
    end
  end

  defp normalize_body(body) when is_map(body), do: body

  defp normalize_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, map} when is_map(map) -> map
      _ -> %{}
    end
  end

  defp normalize_body(_), do: %{}

  defp status_callback_url do
    case QlariusWeb.Endpoint.url() do
      url when is_binary(url) and url != "" -> "#{url}/webhooks/qai/sendblue/status"
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp config(key, default \\ nil) do
    Application.get_env(:qlarius, :qai_messaging, [])
    |> Keyword.get(key, default)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(str) when is_binary(str), do: str
  defp blank_to_nil(other), do: to_string(other)
end
