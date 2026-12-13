defmodule Qlarius.Accounts.SignupRollout do
  @moduledoc false

  # `:task_first_cohort` stays `:off` in shipped config. That leaves routing
  # and follow-up on their own switches and only labels events as holdout.
  # When set to `:internal` for a local experiment, the holdout bucket keeps
  # today's experience while the cohort bucket can take the new path.

  def group(seed \\ nil) do
    case Application.get_env(:qlarius, :task_first_cohort, :off) do
      :internal ->
        if Qlarius.Accounts.SignupIntent.routing_enabled?(), do: bucket(seed), else: "holdout"

      _ ->
        "holdout"
    end
  end

  def routing_for?(seed \\ nil) do
    Qlarius.Accounts.SignupIntent.routing_enabled?() and allowed?(seed)
  end

  def followup_for?(seed \\ nil) do
    Qlarius.Accounts.SignupIntent.followup_enabled?() and allowed?(seed)
  end

  def production_controls_off? do
    Application.get_env(:qlarius, :task_first_routing, false) != true and
      Application.get_env(:qlarius, :task_first_followup, false) != true and
      Application.get_env(:qlarius, :task_first_cohort, :off) == :off
  end

  defp allowed?(seed) do
    case Application.get_env(:qlarius, :task_first_cohort, :off) do
      :internal -> group(seed) == "cohort"
      :off -> true
      _ -> false
    end
  end

  defp bucket(seed) do
    if rem(:erlang.phash2(seed), 2) == 0, do: "cohort", else: "holdout"
  end
end
