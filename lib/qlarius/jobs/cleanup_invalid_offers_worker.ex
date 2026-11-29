defmodule Qlarius.Jobs.CleanupInvalidOffersWorker do
  use Oban.Worker, queue: :default, max_attempts: 1

  import Ecto.Query
  alias Qlarius.Repo
  alias Qlarius.Sponster.{Offer, AdEvent}
  alias Qlarius.Sponster.Campaigns.{Campaign, TargetPopulation}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    require Logger
    Logger.info("CleanupInvalidOffersWorker: Starting cleanup")

    {deactivated_count, orphaned_count, completed_count} = cleanup_invalid_offers()

    Logger.info(
      "CleanupInvalidOffersWorker: Cleanup complete - deactivated campaigns: #{deactivated_count}, orphaned: #{orphaned_count}, completed media runs: #{completed_count}"
    )

    :ok
  end

  defp cleanup_invalid_offers do
    deactivated_count = cleanup_offers_for_deactivated_campaigns()
    orphaned_count = cleanup_orphaned_offers()
    completed_count = cleanup_completed_media_run_offers()

    {deactivated_count, orphaned_count, completed_count}
  end

  defp cleanup_offers_for_deactivated_campaigns do
    require Logger

    {count, _} =
      from(o in Offer,
        join: c in Campaign,
        on: o.campaign_id == c.id,
        where: not is_nil(c.deactivated_at)
      )
      |> Repo.delete_all()

    Logger.info("CleanupInvalidOffersWorker: Deleted #{count} offers for deactivated campaigns")
    count
  end

  defp cleanup_orphaned_offers do
    require Logger

    missing_population =
      from(tp in TargetPopulation,
        where:
          tp.me_file_id == parent_as(:offer).me_file_id and
            tp.target_band_id == parent_as(:offer).target_band_id
      )

    {count, _} =
      from(o in Offer, as: :offer, where: not exists(missing_population))
      |> Repo.delete_all()

    Logger.info("CleanupInvalidOffersWorker: Deleted #{count} orphaned offers")
    count
  end

  # One grouped count of completed ad events. A count per live offer also
  # queried the pairs that are still under their frequency.
  defp cleanup_completed_media_run_offers do
    require Logger

    completions =
      from(ae in AdEvent,
        where: ae.is_offer_complete == true,
        group_by: [ae.me_file_id, ae.media_run_id],
        select: %{
          me_file_id: ae.me_file_id,
          media_run_id: ae.media_run_id,
          completed_count: count(ae.id)
        }
      )

    {count, _} =
      from(o in Offer,
        join: mr in assoc(o, :media_run),
        join: c in subquery(completions),
        on: c.me_file_id == o.me_file_id and c.media_run_id == o.media_run_id,
        where: not is_nil(mr.frequency) and c.completed_count >= mr.frequency
      )
      |> Repo.delete_all()

    Logger.info("CleanupInvalidOffersWorker: Deleted #{count} offers for completed media runs")
    count
  end
end
