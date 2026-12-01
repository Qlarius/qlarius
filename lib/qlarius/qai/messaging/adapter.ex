defmodule Qlarius.Qai.Messaging.Adapter do
  @moduledoc """
  Provider-agnostic behaviour for Qai's headless Messages transport
  (iMessage with automatic RCS/SMS fallback).
  """

  @type phone :: String.t()
  @type opts :: keyword()
  @type send_result ::
          {:ok, %{external_id: String.t() | nil, status: String.t()}} | {:error, term()}

  @type inbound_message :: %{
          external_id: String.t() | nil,
          from_number: String.t(),
          to_number: String.t() | nil,
          content: String.t(),
          media_url: String.t() | nil,
          provider: String.t(),
          raw: map()
        }

  @type status_event :: %{
          external_id: String.t(),
          status: String.t(),
          error_message: String.t() | nil,
          raw: map()
        }

  @callback provider_name() :: String.t()
  @callback send_message(to_number :: phone(), content :: String.t(), opts()) :: send_result()
  @callback send_contact_card(to_number :: phone(), vcard_url :: String.t(), opts()) ::
              send_result()
  @callback send_typing_indicator(to_number :: phone(), opts()) :: :ok | {:error, term()}
  @callback verify_webhook(conn :: Plug.Conn.t(), raw_body :: binary()) :: :ok | {:error, term()}
  @callback parse_inbound(params :: map()) :: {:ok, inbound_message()} | {:error, term()}
  @callback parse_status(params :: map()) :: {:ok, status_event()} | {:error, term()}
end
