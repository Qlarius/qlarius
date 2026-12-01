defmodule Qlarius.Jobs.CleanupInvalidOffersWorker do
  # Oban does not check out a connection for perform/1. Each Repo call checks
  # one out and returns it when that query finishes.
  #
  # Finding the offers is a read, and that checkout ends when the read does.
  # Deleting them used to be one statement per cleanup, so the connection and
  # its row locks stayed until every matching offer was gone. Web requests
  # waiting on a connection or on those rows were dropped from the pool queue.
  # Deletes run in small batches. Each batch commits, releases its locks, and
  # returns the connection before the next batch starts.
  use Oban.Worker, queue: :default, max_attempts: 1

  import Ecto.Query
  alias Qlarius.Repo
  alias Qlarius.Sponster.{Offer, AdEvent}
  alias Qlarius.Sponster.Campaigns.{Campaign, TargetPopulation}

  @delete_batch 200

  # Postgres cancels a delete that runs past this, and the connection goes
  # back to the pool. The pool timeout sits above it as a backstop. The reads
  # that find the ids are not under this cap: cancelling the completion scan
  # would skip the rest of the day's cleanup (max_attempts: 1).
  @statement_timeout_ms 4_000
  @query_timeout_ms 5_000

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

    ids =
      from(o in Offer,
        join: c in Campaign,
        on: o.campaign_id == c.id,
        where: not is_nil(c.deactivated_at),
        select: o.id
      )
      |> Repo.all()

    count = delete_ids(ids)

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

    ids =
      from(o in Offer, as: :offer, where: not exists(missing_population), select: o.id)
      |> Repo.all()

    count = delete_ids(ids)

    Logger.info("CleanupInvalidOffersWorker: Deleted #{count} orphaned offers")
    count
  end

  # One grouped count of completed ad events, as a read. A count per live
  # offer also queried the pairs that are still under their frequency. The
  # matching offer ids are deleted afterwards, in batches, so the scan does
  # not hold row locks.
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

    ids =
      from(o in Offer,
        join: mr in assoc(o, :media_run),
        join: c in subquery(completions),
        on: c.me_file_id == o.me_file_id and c.media_run_id == o.media_run_id,
        where: not is_nil(mr.frequency) and c.completed_count >= mr.frequency,
        select: o.id
      )
      |> Repo.all()

    count = delete_ids(ids)

    Logger.info("CleanupInvalidOffersWorker: Deleted #{count} offers for completed media runs")
    count
  end

  defp delete_ids([]), do: 0

  defp delete_ids(ids) do
    ids
    |> Enum.chunk_every(@delete_batch)
    |> Enum.reduce(0, fn batch, count ->
      count + delete_batch(batch)
    end)
  end

  defp delete_batch(ids) do
    bounded("delete offers", fn ->
      {deleted, _} =
        from(o in Offer, where: o.id in ^ids)
        |> Repo.delete_all()

      deleted
    end)
  end

  # One delete on one checkout. A cancelled statement fails this run. Batches
  # already committed stay deleted, and the next night continues.
  defp bounded(step, fun) do
    {:ok, result} =
      Repo.transaction(
        fn ->
          Repo.query!("SET LOCAL statement_timeout = #{@statement_timeout_ms}")
          fun.()
        end,
        timeout: @query_timeout_ms
      )

    result
  rescue
    error in Postgrex.Error ->
      require Logger

      if match?(%{postgres: %{code: :query_canceled}}, error) do
        Logger.error(
          "CleanupInvalidOffersWorker: #{step} was cancelled by Postgres after " <>
            "#{@statement_timeout_ms}ms. The connection went back to the pool. " <>
            "Offers already deleted stay deleted; the next run continues."
        )
      end

      reraise error, __STACKTRACE__
  end
end
