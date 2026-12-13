defmodule Qlarius.Accounts.SignupEvents do
  @moduledoc false

  alias Qlarius.Auth.AuditLog

  @table :qlarius_signup_events
  @kept [:attempt_id, :surface, :action_class, :brand, :account, :sign_in, :rollout, :outcome]

  def record(event, attrs) when is_atom(event) and is_map(attrs) do
    identity = attrs[:attempt_id] || attrs[:dedupe_id] || System.unique_integer([:positive])

    if claim({identity, event, attrs[:outcome]}) do
      AuditLog.log(event, compact(attrs))
    end

    :ok
  end

  defp compact(attrs) do
    attrs
    |> Map.take(@kept)
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  defp claim(key) do
    ensure_table()
    :ets.insert_new(@table, {key, System.system_time(:second)})
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:named_table, :public, :set])
        rescue
          ArgumentError -> :ok
        end

      _ ->
        :ok
    end
  end
end
