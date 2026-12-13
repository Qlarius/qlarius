defmodule Qlarius.Accounts.SignupRollout do
  @moduledoc false

  def group(seed \\ nil) do
    case Application.get_env(:qlarius, :task_first_cohort, :off) do
      :internal ->
        if Qlarius.Accounts.SignupIntent.routing_enabled?(), do: bucket(seed), else: "holdout"

      _ ->
        "holdout"
    end
  end

  defp bucket(seed) do
    if rem(:erlang.phash2(seed), 2) == 0, do: "cohort", else: "holdout"
  end
end
