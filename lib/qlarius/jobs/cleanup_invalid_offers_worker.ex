defmodule Qlarius.Jobs.CleanupInvalidOffersWorker do
  @moduledoc """
  Nightly cleanup of invalid Sponster offers (deactivated campaigns, orphaned
  target populations, and completed media runs).

  Both reads and deletes run in bounded keyset pages (`o.id > cursor`) under a
  per-page Postgres `statement_timeout`. Each page's matching offers are deleted
  in small batches before reading the next page so no single checkout holds long
  locks or exhausts the DB connection pool. If any page is cancelled by Postgres,
  the step logs an alert and yields so the other independent cleanup steps still
  complete.
  """

  use Oban.Worker, queue: :maintenance, max_attempts: 1

  import Ecto.Query
  require Logger

  alias Qlarius.Repo
  alias Qlarius.Sponster.{AdEvent, Offer, Offers}
  alias Qlarius.Sponster.Campaigns.{Campaign, TargetPopulation}

  @read_batch 500
  @delete_batch 200
  @read_statement_timeout_ms 4_000
  @delete_statement_timeout_ms 4_000
  @query_timeout_ms 5_000

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    Logger.info("CleanupInvalidOffersWorker: Starting cleanup")

    {deactivated_count, deactivated_status} = cleanup_offers_for_deactivated_campaigns()
    {orphaned_count, orphaned_status} = cleanup_orphaned_offers()
    {completed_count, completed_status} = cleanup_completed_media_run_offers()

    skipped_steps =
      [
        if(deactivated_status == :timed_out, do: :deactivated_campaigns),
        if(orphaned_status == :timed_out, do: :orphaned_offers),
        if(completed_status == :timed_out, do: :completed_media_runs)
      ]
      |> Enum.reject(&is_nil/1)

    if skipped_steps != [] do
      Logger.warning(
        "CleanupInvalidOffersWorker: Completed with partial skips steps=#{inspect(skipped_steps)} deactivated=#{deactivated_count} orphaned=#{orphaned_count} completed=#{completed_count}"
      )
    else
      Logger.info(
        "CleanupInvalidOffersWorker: Cleanup complete - deactivated campaigns: #{deactivated_count}, orphaned: #{orphaned_count}, completed media runs: #{completed_count}"
      )
    end

    :ok
  end

  defp cleanup_offers_for_deactivated_campaigns do
    {count, status} =
      paginate_and_delete("deactivated campaigns", 0, 0, fn cursor ->
        from(o in Offer,
          join: c in Campaign,
          on: o.campaign_id == c.id,
          where: o.id > ^cursor and not is_nil(c.deactivated_at),
          order_by: [asc: o.id],
          limit: @read_batch,
          select: o.id
        )
        |> Repo.all()
      end)

    Logger.info("CleanupInvalidOffersWorker: Deleted #{count} offers for deactivated campaigns")
    {count, status}
  end

  defp cleanup_orphaned_offers do
    missing_population =
      from(tp in TargetPopulation,
        where:
          tp.me_file_id == parent_as(:offer).me_file_id and
            tp.target_band_id == parent_as(:offer).target_band_id
      )

    {count, status} =
      paginate_and_delete("orphaned offers", 0, 0, fn cursor ->
        from(o in Offer,
          as: :offer,
          where: o.id > ^cursor and not exists(missing_population),
          order_by: [asc: o.id],
          limit: @read_batch,
          select: o.id
        )
        |> Repo.all()
      end)

    Logger.info("CleanupInvalidOffersWorker: Deleted #{count} orphaned offers")
    {count, status}
  end

  # Pages through offers with a media_run frequency by keyset `o.id > cursor`,
  # queries completed AdEvent counts strictly for that page's `(me_file_id,
  # media_run_id)` pairs, and deletes completed offers immediately before
  # moving to the next page.
  defp cleanup_completed_media_run_offers do
    {count, status} = page_completed_media_runs(0, 0)

    Logger.info("CleanupInvalidOffersWorker: Deleted #{count} offers for completed media runs")
    {count, status}
  end

  defp page_completed_media_runs(cursor, total_deleted) do
    case bounded(
           "read completed media run candidates (cursor=#{cursor})",
           @read_statement_timeout_ms,
           fn ->
             from(o in Offer,
               join: mr in assoc(o, :media_run),
               where: o.id > ^cursor and not is_nil(mr.frequency),
               order_by: [asc: o.id],
               limit: @read_batch,
               select: {o.id, o.me_file_id, o.media_run_id, mr.frequency}
             )
             |> Repo.all()
           end
         ) do
      {:error, :query_canceled} ->
        {total_deleted, :timed_out}

      {:ok, []} ->
        {total_deleted, :ok}

      {:ok, candidates} ->
        next_cursor = candidates |> List.last() |> elem(0)
        me_file_ids = candidates |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
        media_run_ids = candidates |> Enum.map(&elem(&1, 2)) |> Enum.uniq()

        case bounded(
               "count completed ad_events (cursor=#{cursor})",
               @read_statement_timeout_ms,
               fn ->
                 from(ae in AdEvent,
                   where:
                     ae.is_offer_complete == true and
                       ae.me_file_id in ^me_file_ids and
                       ae.media_run_id in ^media_run_ids,
                   group_by: [ae.me_file_id, ae.media_run_id],
                   select: {{ae.me_file_id, ae.media_run_id}, count(ae.id)}
                 )
                 |> Repo.all()
                 |> Map.new()
               end
             ) do
          {:error, :query_canceled} ->
            {total_deleted, :timed_out}

          {:ok, counts_by_pair} ->
            ids_to_delete =
              candidates
              |> Enum.filter(fn {_id, mf_id, mr_id, freq} ->
                Map.get(counts_by_pair, {mf_id, mr_id}, 0) >= freq
              end)
              |> Enum.map(&elem(&1, 0))

            case delete_ids_bounded(ids_to_delete) do
              {:ok, deleted} ->
                if length(candidates) < @read_batch do
                  {total_deleted + deleted, :ok}
                else
                  page_completed_media_runs(next_cursor, total_deleted + deleted)
                end

              {:error, :query_canceled, partial_deleted} ->
                {total_deleted + partial_deleted, :timed_out}
            end
        end
    end
  end

  defp paginate_and_delete(step, cursor, total_deleted, fetch_page_fun) do
    case bounded("read #{step} (cursor=#{cursor})", @read_statement_timeout_ms, fn ->
           fetch_page_fun.(cursor)
         end) do
      {:error, :query_canceled} ->
        {total_deleted, :timed_out}

      {:ok, []} ->
        {total_deleted, :ok}

      {:ok, ids} ->
        next_cursor = List.last(ids)

        case delete_ids_bounded(ids) do
          {:ok, deleted} ->
            if length(ids) < @read_batch do
              {total_deleted + deleted, :ok}
            else
              paginate_and_delete(step, next_cursor, total_deleted + deleted, fetch_page_fun)
            end

          {:error, :query_canceled, partial_deleted} ->
            {total_deleted + partial_deleted, :timed_out}
        end
    end
  end

  defp delete_ids_bounded([]), do: {:ok, 0}

  defp delete_ids_bounded(ids) do
    ids
    |> Enum.chunk_every(@delete_batch)
    |> Enum.reduce_while({:ok, 0}, fn batch, {:ok, acc} ->
      case bounded("delete offers", @delete_statement_timeout_ms, fn ->
             from(o in Offer,
               where: o.id in ^batch,
               select: {o.me_file_id, o.is_current, o.is_throttled}
             )
             |> Repo.delete_all()
           end) do
        {:ok, {deleted, rows}} ->
          freed_me_file_ids =
            for {me_file_id, true, true} <- List.wrap(rows), do: me_file_id

          Offers.mark_me_files_due_now(freed_me_file_ids)
          {:cont, {:ok, acc + deleted}}

        {:error, :query_canceled} ->
          {:halt, {:error, :query_canceled, acc}}
      end
    end)
  end

  defp bounded(step, timeout_ms, fun) do
    {:ok, result} =
      Repo.transaction(
        fn ->
          Repo.query!("SET LOCAL statement_timeout = #{timeout_ms}")
          fun.()
        end,
        timeout: @query_timeout_ms
      )

    {:ok, result}
  rescue
    error in Postgrex.Error ->
      if match?(%{postgres: %{code: :query_canceled}}, error) do
        Logger.error(
          "CleanupInvalidOffersWorker: #{step} was cancelled by Postgres after #{timeout_ms}ms. Connection returned to pool; skipping remainder of this step."
        )

        {:error, :query_canceled}
      else
        reraise error, __STACKTRACE__
      end
  end
end
