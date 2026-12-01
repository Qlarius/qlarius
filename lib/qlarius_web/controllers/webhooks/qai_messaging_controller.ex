defmodule QlariusWeb.Webhooks.QaiMessagingController do
  use QlariusWeb, :controller

  require Logger

  alias Qlarius.Jobs.ProcessQaiInboundMessageWorker
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Sessions

  def inbound(conn, %{"provider" => provider} = params) do
    with {:ok, adapter} <- Messaging.adapter_for(provider),
         :ok <- adapter.verify_webhook(conn, ""),
         {:ok, message} <- adapter.parse_inbound(params) do
      unless message.external_id && Sessions.message_exists_by_external_id?(message.external_id) do
        %{
          "external_id" => message.external_id,
          "from_number" => message.from_number,
          "to_number" => message.to_number,
          "content" => message.content,
          "media_url" => message.media_url,
          "provider" => message.provider
        }
        |> ProcessQaiInboundMessageWorker.build_job()
        |> Oban.insert()
      end

      json(conn, %{ok: true})
    else
      {:error, :invalid_signature} ->
        conn |> put_status(:unauthorized) |> json(%{error: "invalid_signature"})

      {:error, :unknown_provider} ->
        conn |> put_status(:not_found) |> json(%{error: "unknown_provider"})

      {:error, reason} when reason in [:outbound_echo, :empty_message] ->
        json(conn, %{ok: true, ignored: reason})

      {:error, reason} ->
        Logger.warning("QaiMessagingController.inbound ignored payload: #{inspect(reason)}")
        conn |> put_status(:unprocessable_entity) |> json(%{error: to_string(reason)})
    end
  end

  def status(conn, %{"provider" => provider} = params) do
    with {:ok, adapter} <- Messaging.adapter_for(provider),
         :ok <- adapter.verify_webhook(conn, ""),
         {:ok, event} <- adapter.parse_status(params) do
      _ = Sessions.update_delivery_status(event.external_id, event.status)
      json(conn, %{ok: true})
    else
      {:error, :invalid_signature} ->
        conn |> put_status(:unauthorized) |> json(%{error: "invalid_signature"})

      {:error, :unknown_provider} ->
        conn |> put_status(:not_found) |> json(%{error: "unknown_provider"})

      {:error, reason} ->
        Logger.debug("QaiMessagingController.status ignored payload: #{inspect(reason)}")
        json(conn, %{ok: true, ignored: reason})
    end
  end
end
