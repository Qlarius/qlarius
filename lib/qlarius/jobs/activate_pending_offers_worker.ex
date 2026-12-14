defmodule Qlarius.Jobs.ActivatePendingOffersWorker do
  # One run at a time for as long as a job is queued or executing. A slow cycle
  # must not stack on the next cron tick and hold the database pool.
  #
  # Oban does not check out a connection for perform/1. Each Repo call checks
  # one out and returns it when that query finishes. Batches keep each checkout
  # short, and Postgres statement_timeout returns any slow connection before
  # the shared pool drops web requests (CoDel, default queue interval 2s).
  #
  # Execution order every tick:
  #   1. Unthrottled offers (`is_throttled = false`) always run first with their
  #      own time budget and zero throttle math.
  #   2. Throttled offers (`is_throttled = true`) run second with their own time
  #      budget, reading only MeFiles whose `next_activation_check_at <= now`
  #      via `me_files_next_activation_check_at_index` and evaluating each batch
  #      set-based in Postgres.
  #   3. When the due queue is empty and time remains, a cursor-based safety-net
  #      sweep walks `me_files` every 6 hours (and once after deploy) to catch
  #      any MeFile not yet scheduled or missed by an external write path.
  use Oban.Worker,
    queue: :activations,
    max_attempts: 1,
    unique: [
      period: :infinity,
      states: [:available, :scheduled, :executing, :retryable]
    ]

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.CampaignFilters
  alias Qlarius.Sponster.Campaigns.CampaignPubSub
  alias Qlarius.Sponster.Offer
  alias Qlarius.Sponster.Offers
  alias Qlarius.System, as: QSystem
  alias Qlarius.YouData.MeFiles.MeFile

  @unthrottled_batch_size 50
  @unthrottled_budget_ms 1_500

  @throttled_batch_size 25
  @throttled_budget_ms 1_500

  @sweep_slice_size 50
  @sweep_interval_seconds 6 * 3_600
  @sweep_cursor_key "activate_pending_offers_sweep_cursor"
  @sweep_completed_at_key "activate_pending_offers_sweep_completed_at"

  # Postgres cancels a statement at @statement_timeout_ms and the connection
  # goes back to the pool. The pool timeout sits above it as a backstop. When
  # that one fires the connection is dropped and Postgres keeps running the
  # statement with nobody waiting for the result.
  @statement_timeout_ms 4_000
  @query_timeout_ms 5_000

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    run(now)
  end

  @doc false
  def run(%NaiveDateTime{} = now) do
    require Logger

    now = NaiveDateTime.truncate(now, :second)
    Logger.info("📊 ActivatePendingOffersWorker: Starting activation cycle")

    unthrottled_started = System.monotonic_time(:millisecond)
    unthrottled_activated = activate_unthrottled_offers(now, unthrottled_started)

    throttled_started = System.monotonic_time(:millisecond)
    campaign_schedule = Offers.load_campaign_schedule(now, &bounded/2)
    max_per_category = Offers.ptp_max_active_per_category()
    due = run_due_throttled_pass(now, throttled_started, campaign_schedule, max_per_category)
    sweep = maybe_run_sweep(now, throttled_started, due, campaign_schedule, max_per_category)

    throttled_activated = due.activated + sweep.activated
    throttled_blocked = due.blocked + sweep.blocked
    me_files_processed = due.processed + sweep.processed
    deferred = due.deferred

    if throttled_activated > 0 do
      broadcast_activations()
    end

    if unthrottled_activated == 0 and throttled_activated == 0 and deferred == 0 do
      Logger.info(
        "ActivatePendingOffersWorker: nothing to activate " <>
          "(#{me_files_processed} throttled MeFiles, #{throttled_blocked} already at cap)"
      )
    end

    if deferred > 0 do
      Logger.warning(
        "ActivatePendingOffersWorker: deferred #{deferred} due throttled MeFiles after " <>
          "#{@throttled_budget_ms}ms. The next cron tick continues them."
      )
    end

    Logger.info("""
    📊 ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    📊 ACTIVATION CYCLE SUMMARY
    📊 ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    📊 Unthrottled offers activated: #{unthrottled_activated}
    📊 Throttled offers activated:   #{throttled_activated} (due: #{due.activated}, sweep: #{sweep.activated})
    📊 Total offers activated:       #{unthrottled_activated + throttled_activated}
    📊 ─────────────────────────────────────────────────────
    📊 MeFiles processed:            #{me_files_processed} (due: #{due.processed}, sweep: #{sweep.processed})
    📊 MeFiles blocked (throttled):  #{throttled_blocked}
    📊 MeFiles deferred:             #{deferred}
    📊 ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    """)

    :ok
  end

  defp activate_unthrottled_offers(now, started) do
    require Logger

    total = activate_unthrottled_batch(now, started, 0)

    Logger.info("ActivatePendingOffersWorker: Activated #{total} unthrottled offers")

    if total > 0 do
      broadcast_activations()
    end

    total
  end

  defp activate_unthrottled_batch(now, started, total) do
    if over_budget?(started, @unthrottled_budget_ms) and total > 0 do
      total
    else
      {count, _} =
        bounded("unthrottled batch update", fn ->
          from(o in Offer, where: o.id in subquery(due_unthrottled_ids(now)))
          |> Repo.update_all(set: [is_current: true, updated_at: now])
        end)

      # A short batch is the last one, so no extra lookup just to find nothing.
      if count < @unthrottled_batch_size do
        total + count
      else
        activate_unthrottled_batch(now, started, total + count)
      end
    end
  end

  # The order matches offers_pending_unthrottled_index, so the lookup stops
  # after one batch of index entries and returns at once when nothing is due.
  defp due_unthrottled_ids(now) do
    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.is_current == false,
      where: o.is_throttled == false,
      where: o.pending_until <= ^now,
      order_by: [asc: o.pending_until, asc: o.id],
      limit: ^@unthrottled_batch_size,
      select: o.id
    )
    |> CampaignFilters.live_now(now)
  end

  defp run_due_throttled_pass(now, started, campaign_schedule, max_per_category) do
    acc = %{activated: 0, blocked: 0, processed: 0, deferred?: false}
    result = process_due_slices(now, started, nil, campaign_schedule, max_per_category, acc)

    deferred =
      if result.deferred? do
        count_remaining_due_me_files(now)
      else
        0
      end

    Map.put(result, :deferred, deferred)
  end

  defp process_due_slices(now, started, cursor, campaign_schedule, max_per_category, acc) do
    if over_budget?(started, @throttled_budget_ms) and acc.processed > 0 do
      %{acc | deferred?: true}
    else
      rows = next_due_me_files(now, cursor)

      case rows do
        [] ->
          acc

        _ ->
          ids = Enum.map(rows, &elem(&1, 0))
          {last_id, last_at} = List.last(rows)

          batch =
            Offers.activate_and_schedule_throttled_batch(ids, now,
              campaign_schedule: campaign_schedule,
              max_per_category: max_per_category,
              run_bounded: &bounded/2
            )

          updated = %{
            activated: acc.activated + batch.activated,
            blocked: acc.blocked + batch.blocked,
            processed: acc.processed + length(ids),
            deferred?: false
          }

          if length(rows) < @throttled_batch_size do
            updated
          else
            process_due_slices(
              now,
              started,
              {last_at, last_id},
              campaign_schedule,
              max_per_category,
              updated
            )
          end
      end
    end
  end

  defp next_due_me_files(now, nil) do
    bounded("due throttled me_files lookup", fn ->
      from(mf in MeFile,
        where: not is_nil(mf.next_activation_check_at),
        where: mf.next_activation_check_at <= ^now,
        order_by: [asc: mf.next_activation_check_at, asc: mf.id],
        limit: ^@throttled_batch_size,
        select: {mf.id, mf.next_activation_check_at}
      )
      |> Repo.all()
    end)
  end

  defp next_due_me_files(now, {last_at, last_id}) do
    bounded("due throttled me_files lookup", fn ->
      from(mf in MeFile,
        where: not is_nil(mf.next_activation_check_at),
        where: mf.next_activation_check_at <= ^now,
        where:
          mf.next_activation_check_at > ^last_at or
            (mf.next_activation_check_at == ^last_at and mf.id > ^last_id),
        order_by: [asc: mf.next_activation_check_at, asc: mf.id],
        limit: ^@throttled_batch_size,
        select: {mf.id, mf.next_activation_check_at}
      )
      |> Repo.all()
    end)
  end

  defp count_remaining_due_me_files(now) do
    bounded("due throttled remaining count", fn ->
      from(mf in MeFile,
        where: not is_nil(mf.next_activation_check_at),
        where: mf.next_activation_check_at <= ^now,
        select: count(mf.id)
      )
      |> Repo.one()
    end)
  end

  defp maybe_run_sweep(_now, _started, %{deferred?: true}, _campaign_schedule, _max_per_category) do
    %{activated: 0, blocked: 0, processed: 0}
  end

  defp maybe_run_sweep(now, started, _due, campaign_schedule, max_per_category) do
    if over_budget?(started, @throttled_budget_ms) do
      %{activated: 0, blocked: 0, processed: 0}
    else
      cursor = QSystem.get_global_variable_int(@sweep_cursor_key, 0)

      completed_at =
        parse_sweep_completed_at(QSystem.get_global_variable(@sweep_completed_at_key))

      if sweep_needed?(cursor, completed_at, now) do
        run_sweep_slices(now, started, cursor, campaign_schedule, max_per_category, %{
          activated: 0,
          blocked: 0,
          processed: 0
        })
      else
        %{activated: 0, blocked: 0, processed: 0}
      end
    end
  end

  defp sweep_needed?(cursor, _completed_at, _now) when cursor > 0, do: true
  defp sweep_needed?(_cursor, nil, _now), do: true

  defp sweep_needed?(_cursor, %NaiveDateTime{} = completed_at, now) do
    NaiveDateTime.diff(now, completed_at, :second) >= @sweep_interval_seconds
  end

  defp run_sweep_slices(now, started, cursor, campaign_schedule, max_per_category, acc) do
    rows = next_sweep_slice(cursor, campaign_schedule)

    case rows do
      [] ->
        finish_sweep(now)
        acc

      _ ->
        {updated, halted?, last_cursor} =
          rows
          |> Enum.chunk_every(@throttled_batch_size)
          |> Enum.reduce_while({acc, false, cursor}, fn chunk_rows, {batch_acc, _, _} ->
            chunk_last_id = chunk_rows |> List.last() |> hd()
            candidate_ids = for [id, true] <- chunk_rows, do: id

            next_acc =
              if candidate_ids == [] do
                batch_acc
              else
                batch =
                  Offers.activate_and_schedule_throttled_batch(candidate_ids, now,
                    campaign_schedule: campaign_schedule,
                    max_per_category: max_per_category,
                    run_bounded: &bounded/2
                  )

                %{
                  activated: batch_acc.activated + batch.activated,
                  blocked: batch_acc.blocked + batch.blocked,
                  processed: batch_acc.processed + length(candidate_ids)
                }
              end

            QSystem.set_global_variable(@sweep_cursor_key, Integer.to_string(chunk_last_id))

            if over_budget?(started, @throttled_budget_ms) do
              {:halt, {next_acc, true, chunk_last_id}}
            else
              {:cont, {next_acc, false, chunk_last_id}}
            end
          end)

        cond do
          halted? ->
            updated

          length(rows) < @sweep_slice_size ->
            finish_sweep(now)
            updated

          true ->
            run_sweep_slices(
              now,
              started,
              last_cursor,
              campaign_schedule,
              max_per_category,
              updated
            )
        end
    end
  end

  defp next_sweep_slice(cursor, %{all_active_ids: []}) do
    bounded("throttled sweep slice", fn ->
      %{rows: rows} =
        Repo.query!(
          """
          SELECT mf.id, (mf.next_activation_check_at IS NOT NULL) AS needs_check
          FROM me_files mf
          WHERE mf.id > $1
          ORDER BY mf.id
          LIMIT $2
          """,
          [cursor, @sweep_slice_size]
        )

      rows
    end)
  end

  defp next_sweep_slice(cursor, %{all_active_ids: active_campaign_ids}) do
    bounded("throttled sweep slice", fn ->
      %{rows: rows} =
        Repo.query!(
          """
          WITH slice AS (
            SELECT mf.id, mf.next_activation_check_at
            FROM me_files mf
            WHERE mf.id > $1
            ORDER BY mf.id
            LIMIT $2
          )
          SELECT
            s.id,
            (
              s.next_activation_check_at IS NOT NULL
              OR EXISTS (
                SELECT 1
                FROM offers o
                WHERE o.me_file_id = s.id
                  AND o.is_current = FALSE
                  AND o.is_throttled = TRUE
                  AND o.pending_until IS NOT NULL
                  AND o.campaign_id = ANY($3::int[])
              )
            ) AS needs_check
          FROM slice s
          ORDER BY s.id
          """,
          [cursor, @sweep_slice_size, active_campaign_ids]
        )

      rows
    end)
  end

  defp finish_sweep(now) do
    QSystem.set_global_variable(@sweep_cursor_key, "0")
    QSystem.set_global_variable(@sweep_completed_at_key, NaiveDateTime.to_iso8601(now))
  end

  defp parse_sweep_completed_at(nil), do: nil

  defp parse_sweep_completed_at(value) when is_binary(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, dt} -> dt
      _ -> nil
    end
  end

  defp over_budget?(started, budget_ms) do
    System.monotonic_time(:millisecond) - started >= budget_ms
  end

  # One statement on one checkout, with Postgres holding the time limit. A
  # cancelled statement fails this run and names the step. Batches already
  # written stay written and the next cron tick picks up the rest.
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
          "ActivatePendingOffersWorker: #{step} was cancelled by Postgres after " <>
            "#{@statement_timeout_ms}ms. The connection went back to the pool and the " <>
            "next cron tick retries."
        )
      end

      reraise error, __STACKTRACE__
  end

  defp broadcast_activations do
    CampaignPubSub.broadcast_offers_activated()
  end

  @telemetry_id "qlarius-activate-pending-offers-skip"

  @doc false
  def attach_skip_logger do
    :telemetry.detach(@telemetry_id)

    :telemetry.attach(
      @telemetry_id,
      [:oban, :plugin, :stop],
      &__MODULE__.handle_unique_skip/4,
      nil
    )
  end

  @doc false
  def handle_unique_skip(_event, _measure, %{plugin: Oban.Plugins.Cron, jobs: jobs}, _config) do
    Enum.each(jobs, &log_unique_skip/1)
  end

  def handle_unique_skip(_event, _measure, _meta, _config), do: :ok

  defp log_unique_skip(%{
         worker: "Qlarius.Jobs.ActivatePendingOffersWorker",
         conflict?: true,
         id: id,
         state: state
       }) do
    require Logger

    Logger.warning(
      "ActivatePendingOffersWorker: skipped, job #{id} is still #{state}. " <>
        "A new run waits until that row leaves #{state}; Lifeline discards a stuck executing job 30 minutes after it started."
    )
  end

  defp log_unique_skip(_job), do: :ok
end
