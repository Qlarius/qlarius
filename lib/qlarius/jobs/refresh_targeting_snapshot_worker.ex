defmodule Qlarius.Jobs.RefreshTargetingSnapshotWorker do
  @moduledoc """
  Rebuilds the targeting snapshot and sends it to every node.

  Uniqueness only merges waiting jobs; two can still run at once. That is safe
  because a node ignores any snapshot older than the one it holds. The cron
  entry repairs anything a write path did not announce.
  """

  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled]]

  alias Qlarius.YouData.TagRecommendations.{Rollout, TargetingSnapshot}

  @settle_seconds 15

  @doc """
  Asks for a refresh shortly, so a burst of edits costs one rebuild. Does
  nothing while personalized scoring is off.
  """
  def request do
    if Rollout.scoring_mode() != :off do
      %{} |> new(schedule_in: @settle_seconds) |> Oban.insert()
    end

    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    if Rollout.scoring_mode() != :off do
      TargetingSnapshot.publish(TargetingSnapshot.build())
    end

    :ok
  end
end
