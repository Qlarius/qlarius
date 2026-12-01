defmodule Qlarius.Qai.Messaging.Adapters.Local do
  @moduledoc """
  Local dev & test messaging adapter. Stores simulated outbound messages in ETS
  and broadcasts them over PubSub so `/dev/qai_messages` and automated tests can
  inspect texts and `.vcf` contact cards without external API calls.
  """

  @behaviour Qlarius.Qai.Messaging.Adapter

  @table :qai_local_messages
  @topic "qai_messaging:local_feed"

  @impl true
  def provider_name, do: "local"

  def topic, do: @topic

  @impl true
  def send_message(to_number, content, opts \\ []) do
    record = %{
      external_id: "local_out_#{System.unique_integer([:positive, :monotonic])}",
      direction: :outbound,
      kind: :text,
      to_number: to_number,
      from_number: Keyword.get(opts, :from_number) || configured_phone(),
      content: content,
      media_url: Keyword.get(opts, :media_url),
      status: "delivered",
      sent_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }

    store_and_broadcast(record)
    {:ok, %{external_id: record.external_id, status: "delivered"}}
  end

  @impl true
  def send_contact_card(to_number, vcard_url, opts \\ []) do
    record = %{
      external_id: "local_vcf_#{System.unique_integer([:positive, :monotonic])}",
      direction: :outbound,
      kind: :vcard,
      to_number: to_number,
      from_number: Keyword.get(opts, :from_number) || configured_phone(),
      content: Keyword.get(opts, :content) || "",
      media_url: vcard_url,
      status: "delivered",
      sent_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }

    store_and_broadcast(record)
    {:ok, %{external_id: record.external_id, status: "delivered"}}
  end

  @impl true
  def send_typing_indicator(_to_number, _opts \\ []), do: :ok

  @impl true
  def verify_webhook(_conn, _raw_body) do
    cfg = Application.get_env(:qlarius, :qai_messaging, [])

    if Keyword.get(cfg, :adapter) == __MODULE__ and
         Keyword.get(cfg, :allow_local_webhooks, false) == true do
      :ok
    else
      {:error, :invalid_signature}
    end
  end

  @impl true
  def parse_inbound(params) when is_map(params) do
    from_number = Map.get(params, "from_number") || Map.get(params, :from_number)
    content = Map.get(params, "content") || Map.get(params, :content) || ""

    if from_number in [nil, ""] or String.trim(content) == "" do
      {:error, :invalid_payload}
    else
      {:ok,
       %{
         external_id:
           Map.get(params, "external_id") ||
             Map.get(params, :external_id) ||
             "local_in_#{System.unique_integer([:positive, :monotonic])}",
         from_number: from_number,
         to_number: Map.get(params, "to_number") || configured_phone(),
         content: content,
         media_url: Map.get(params, "media_url"),
         provider: provider_name(),
         raw: params
       }}
    end
  end

  def parse_inbound(_), do: {:error, :invalid_payload}

  @impl true
  def parse_status(params) when is_map(params) do
    external_id = Map.get(params, "external_id")
    status = Map.get(params, "status")

    if is_binary(external_id) and is_binary(status) do
      {:ok, %{external_id: external_id, status: status, error_message: nil, raw: params}}
    else
      {:error, :invalid_status_payload}
    end
  end

  def list_messages(phone_number \\ nil) do
    ensure_table()

    @table
    |> :ets.tab2list()
    |> Enum.sort_by(fn {idx, _} -> idx end)
    |> Enum.map(fn {_idx, record} -> record end)
    |> maybe_filter_phone(phone_number)
  end

  def clear do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  defp maybe_filter_phone(records, nil), do: records

  defp maybe_filter_phone(records, phone) do
    Enum.filter(records, fn r -> r.to_number == phone or r.from_number == phone end)
  end

  defp store_and_broadcast(record) do
    ensure_table()
    idx = System.unique_integer([:monotonic])
    :ets.insert(@table, {idx, record})

    Phoenix.PubSub.broadcast(Qlarius.PubSub, @topic, {:qai_local_message, record})

    if pid = Process.get(:qai_local_test_pid) do
      send(pid, {:qai_local_message, record})
    end
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
        rescue
          ArgumentError -> @table
        end

      tid ->
        tid
    end
  end

  defp configured_phone do
    Application.get_env(:qlarius, :qai_messaging, [])
    |> Keyword.get(:phone_number, "+15550100724")
  end
end
