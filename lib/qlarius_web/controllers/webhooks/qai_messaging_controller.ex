defmodule QlariusWeb.Webhooks.QaiMessagingController do
  use QlariusWeb, :controller

  require Logger

  alias Qlarius.Auth
  alias Qlarius.Jobs.ProcessQaiInboundMessageWorker
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Sessions

  def inbound(conn, %{"provider" => provider} = params) do
    with {:ok, adapter} <- Messaging.adapter_for(provider),
         :ok <- adapter.verify_webhook(conn, ""),
         {:ok, message} <- adapter.parse_inbound(params) do
      enqueue_inbound(message)
      json(conn, %{ok: true})
    else
      {:error, :invalid_signature} ->
        conn |> put_status(:unauthorized) |> json(%{error: "invalid_signature"})

      {:error, :unknown_provider} ->
        conn |> put_status(:not_found) |> json(%{error: "unknown_provider"})

      {:error, reason} when reason in [:outbound_echo, :empty_message] ->
        json(conn, %{ok: true, ignored: reason})

      {:error, reason} ->
        Logger.warning(
          "QaiMessagingController.inbound ignored payload: provider=#{provider} reason=#{inspect(reason)}"
        )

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
        Logger.debug(
          "QaiMessagingController.status ignored payload: provider=#{provider} reason=#{inspect(reason)}"
        )

        json(conn, %{ok: true, ignored: reason})
    end
  end

  # Stores registered senders' message text in the retention-controlled
  # `qai_messages` table BEFORE enqueuing Oban so `oban_jobs.args` never holds
  # plaintext message content or phone numbers. For unregistered numbers, only
  # an encrypted phone token (no message body) is placed in job args.
  defp enqueue_inbound(message) do
    external_id = normalize_external_id(message.external_id)
    from_number = Auth.normalize_phone(message.from_number || "")
    content = String.trim(message.content || "")

    unless external_id && Sessions.message_exists_by_external_id?(external_id) do
      case Messaging.resolve_active_target_for_phone(from_number) do
        {:ok, %{me_file: me_file}} ->
          {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

          case Sessions.add_message(session, "user", content,
                 external_id: external_id,
                 delivery_status: "received",
                 metadata: %{"provider" => message.provider}
               ) do
            {:ok, user_msg} ->
              %{
                "message_id" => user_msg.id,
                "external_id" => external_id,
                "provider" => message.provider
              }
              |> ProcessQaiInboundMessageWorker.build_job()
              |> Oban.insert()

            {:error, _changeset} ->
              :ok
          end

        :not_found ->
          %{
            "external_id" => external_id,
            "encrypted_from" => ProcessQaiInboundMessageWorker.encrypt_phone(from_number),
            "unregistered" => true,
            "provider" => message.provider
          }
          |> ProcessQaiInboundMessageWorker.build_job()
          |> Oban.insert()
      end
    end
  end

  defp normalize_external_id(id) when is_binary(id) do
    case String.trim(id) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_external_id(_), do: nil
end
