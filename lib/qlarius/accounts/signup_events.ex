defmodule Qlarius.Accounts.SignupEvents do
  @moduledoc false

  alias Qlarius.Accounts.SignupRollout
  alias Qlarius.Auth.AuditLog

  @table :qlarius_signup_events
  @kept [:attempt_id, :surface, :action_class, :brand, :account, :sign_in, :rollout, :outcome]

  def task_completed(surface, dedupe_id) when is_binary(surface) and is_binary(dedupe_id) do
    record(:task_completed, %{
      dedupe_id: dedupe_id,
      surface: surface,
      action_class: "task",
      outcome: "completed",
      rollout: SignupRollout.group(dedupe_id)
    })
  end

  def milestone_completed(surface, dedupe_id)
      when is_binary(surface) and is_binary(dedupe_id) do
    record(:milestone_completed, %{
      dedupe_id: dedupe_id,
      surface: surface,
      action_class: "milestone",
      outcome: "completed",
      rollout: SignupRollout.group(dedupe_id)
    })
  end

  def recorded?(event, dedupe_id, outcome \\ "completed")
      when is_atom(event) and is_binary(dedupe_id) do
    ensure_table()
    :ets.member(@table, {dedupe_id, event, outcome})
  end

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
