defmodule Qlarius.Sponster.Offers do
  @moduledoc """
  The Offers context.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Qlarius.Jobs.ReconcileOffersForMeFileWorker
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Sponster.Ads.MediaPiecePhase
  alias Qlarius.Sponster.Offer
  alias Qlarius.Sponster.OfferCompletion
  alias Qlarius.Sponster.Campaigns.{BandMatch, TargetPrerequisites}
  alias Qlarius.Sponster.Campaigns.Campaign
  alias Qlarius.Sponster.Campaigns.CampaignFilters
  alias Qlarius.Sponster.Campaigns.CampaignPubSub
  alias Qlarius.System, as: QSystem
  alias Qlarius.Wallets.MeFileStatsBroadcaster
  alias Qlarius.YouData.MeFiles.MeFile

  @completion_kind_full_funnel "full_funnel"
  @completion_kind_banner_max "banner_max"
  @ptp_max_active_per_category_key "PTP_MAX_ACTIVE_PER_CATEGORY"
  @default_ptp_max_active_per_category 2

  # Legacy rows share category_id = 'LEGACY', so key them by row id to avoid
  # lumping unrelated legacy ad categories under one cap.
  @cat_key_sql """
  CASE
    WHEN ac.category_id = 'LEGACY' THEN 'LEGACY:' || ac.id::text
    ELSE ac.category_id
  END
  """

  @doc """
  Returns the list of offers for a user, in descending order of their amount
  """

  # def list_user_offers(user_id) do
  #   from(o in Offer,
  #     join: u in assoc(o, :user),
  #     where: u.id == ^user_id and o.is_current == true,
  #     order_by: [desc: o.amount],
  #     preload: [:ad_category, :media_piece]
  #   )
  #   |> Repo.all()
  # end

  # def count_user_offers(user_id) do
  #   from(o in Offer, join: u in assoc(o, :user), where: u.id == ^user_id)
  #   |> Repo.count()
  # end

  def total_active_offer_amount(nil), do: Decimal.new("0.00")

  def total_active_offer_amount(me_file) do
    me_file.id
    |> list_current_offer_amounts()
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      amounts -> Enum.reduce(amounts, Decimal.new(0), &Decimal.add/2)
    end
  end

  def list_current_offer_amounts(me_file_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file_id and o.is_current == true,
      select: struct(o, [:target_band_id, :offer_amt])
    )
    |> CampaignFilters.live_now(now)
    |> Repo.all()
    |> live_eligible_offers(me_file_id)
    |> Enum.map(& &1.offer_amt)
  end

  def get_offer_with_media_piece!(id) do
    get_offer_with_media_piece(id) || raise Ecto.NoResultsError, queryable: Offer
  end

  def get_offer_with_media_piece(id) do
    case Repo.get(Offer, id) do
      nil -> nil
      offer -> if live_eligible?(offer), do: Repo.preload(offer, :media_piece)
    end
  end

  def live_eligible?(%Offer{} = offer) do
    live_eligible_offers([offer], offer.me_file_id) != []
  end

  def still_available?(%Offer{id: id, me_file_id: me_file_id}) do
    case Repo.get_by(Offer, id: id, me_file_id: me_file_id, is_current: true) do
      nil -> false
      offer -> live_eligible?(offer)
    end
  end

  def live_eligible_offers([], _me_file_id), do: []

  def live_eligible_offers(offers, me_file_id) do
    bands =
      offers
      |> Enum.map(& &1.target_band_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> TargetPrerequisites.affected_bands_for_ids()

    rules = TargetPrerequisites.rules_for_bands(bands)

    {eligible, _cache} =
      Enum.map_reduce(bands, %{}, fn band, cache ->
        {matches?, cache} =
          BandMatch.matches_with_rules?(me_file_id, band.trait_groups, rules, cache)

        {{band.id, matches?}, cache}
      end)

    by_band = Map.new(eligible)
    Enum.filter(offers, &Map.get(by_band, &1.target_band_id, true))
  end

  @doc """
  Creates a pending copy of an offer with a future pending_until timestamp and deletes the original.
  Returns {:ok, new_offer} if successful, {:error, changeset} if creation fails.

  This function is to be updated to check the media_run parameters and create a new offer only if needed. For now, it just creates a new offer with a future pending_until timestamp and deletes the original for demo purposes.
  """
  def create_pending_copy_and_delete_original(offer, hours) do
    pending_until = DateTime.add(DateTime.utc_now(), hours, :hour)

    offer_copy =
      %{offer | id: nil, is_current: false, pending_until: pending_until}
      |> Map.from_struct()
      |> Map.drop([:created_at, :updated_at])

    Multi.new()
    |> Multi.delete(:delete_original, offer)
    |> Multi.insert(:new_offer, Offer.changeset(%Offer{}, offer_copy))
    |> Repo.transaction()
    |> case do
      {:ok, %{new_offer: new_offer}} ->
        if offer.is_throttled, do: mark_me_files_due_now([offer.me_file_id])
        {:ok, new_offer}

      {:error, _failed_operation, changeset, _changes} ->
        {:error, changeset}
    end
  end

  @doc """
  Synchronously refreshes offer statuses for a me_file and notifies subscribers.

  For current 3-tap offers:

  * If a complete AdEvent already exists (e.g. jump just finished) → finalize
    immediately so the offer is never left `is_current`.
  * If `maximum_banner_count` paid banner collects are reached without a jump →
    write a `completion_kind: "banner_max"` complete event (counts toward
    media_run frequency, excluded from engagement reporting) and finalize.
  * Else if still inside `banner_retry_buffer_hours` since the latest banner
    collect → park (`is_current: false`, `pending_until = last_banner + buffer`).

  Then activates pending offers whose `pending_until` has elapsed.

  Listing always restarts at UI phase 0 (banner reveal).
  """
  def refresh_statuses_for_me_file(me_file_id) when is_integer(me_file_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    # Finalize completes / banner-max and park in-buffer banners first so throttle
    # slots free up, then activate due pendings, then park-only newly activated
    # offers (never finalize twice in one refresh).
    {parked_before, finalized} = apply_three_tap_media_run_rules(me_file_id, now, :full)
    activated = activate_pending_for_me_file(me_file_id, now)
    {parked_after, _} = apply_three_tap_media_run_rules(me_file_id, now, :park_only)

    if parked_after > 0 do
      mark_me_files_due_now([me_file_id], now)
    end

    parked = parked_before + parked_after

    MeFileStatsBroadcaster.broadcast_stats_updated(me_file_id)
    MeFileStatsBroadcaster.broadcast_offers_updated(me_file_id)

    if activated > 0 do
      CampaignPubSub.broadcast_offers_activated()
    end

    {:ok, %{activated: activated, parked: parked, finalized: finalized}}
  end

  @doc """
  Deletes every offer for a MeFile and rebuilds them from its current target
  populations. Reconcile creates every eligible offer. Because the MeFile has
  no offers left, it is treated as new: unthrottled offers and throttled offers
  up to its own count are current, and the rest wait as pending. Ad events
  stay, so completed ads stay completed.
  """
  def reset_for_me_file(me_file_id) when is_integer(me_file_id) do
    {deleted, _} = from(o in Offer, where: o.me_file_id == ^me_file_id) |> Repo.delete_all()

    :ok = ReconcileOffersForMeFileWorker.perform(%Oban.Job{args: %{"me_file_id" => me_file_id}})

    counts = Map.get(offer_counts([me_file_id]), me_file_id, %{total: 0, current: 0})

    MeFileStatsBroadcaster.broadcast_stats_updated(me_file_id)
    MeFileStatsBroadcaster.broadcast_offers_updated(me_file_id)

    {:ok, %{deleted: deleted, created: counts.total, current: counts.current}}
  end

  @doc """
  Current 3-tap offers for listing. Always returns UI phase `0` — the funnel
  starts at the banner; in-session progress is owned by `ThreeTapStackComponent`.
  """
  def list_current_three_tap_offers(me_file_id) when is_integer(me_file_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: mp in assoc(o, :media_piece),
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file_id and o.is_current == true and mp.media_piece_type_id == 1,
      order_by: [desc: o.offer_amt],
      preload: [campaign: c, media_piece: :ad_category]
    )
    |> CampaignFilters.live_now(now)
    |> Repo.all()
    |> live_eligible_offers(me_file_id)
    |> Enum.map(fn offer -> {offer, 0} end)
  end

  def list_current_video_offers(me_file_id) when is_integer(me_file_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: mp in assoc(o, :media_piece),
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file_id and o.is_current == true and mp.media_piece_type_id == 2,
      preload: [campaign: c, media_run: [media_piece: :ad_category]]
    )
    |> CampaignFilters.live_now(now)
    |> Repo.all()
    |> live_eligible_offers(me_file_id)
  end

  def completion_kind_full_funnel, do: @completion_kind_full_funnel
  def completion_kind_banner_max, do: @completion_kind_banner_max

  defp apply_three_tap_media_run_rules(me_file_id, now, mode)
       when mode in [:full, :park_only] do
    phase_1_id = three_tap_phase_1_id()

    current_three_tap_offers(me_file_id)
    |> Enum.reduce({0, 0}, fn offer, {parked, finalized} ->
      case apply_offer_status_rules(offer, phase_1_id, now, mode) do
        :finalized -> {parked, finalized + 1}
        :parked -> {parked + 1, finalized}
        :unchanged -> {parked, finalized}
      end
    end)
  end

  defp current_three_tap_offers(me_file_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: mp in assoc(o, :media_piece),
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file_id and o.is_current == true and mp.media_piece_type_id == 1,
      preload: [:media_run]
    )
    |> CampaignFilters.live_now(now)
    |> Repo.all()
  end

  defp apply_offer_status_rules(offer, phase_1_id, now, :full) do
    case latest_complete_event_at(offer.id) do
      %NaiveDateTime{} = completed_at ->
        case OfferCompletion.finalize(offer.id, completed_at) do
          {:ok, :already_finalized} -> :unchanged
          {:ok, _} -> :finalized
          {:error, _} -> :unchanged
        end

      nil ->
        apply_banner_rules(offer, phase_1_id, now, :full)
    end
  end

  defp apply_offer_status_rules(offer, phase_1_id, now, :park_only) do
    apply_banner_rules(offer, phase_1_id, now, :park_only)
  end

  defp apply_banner_rules(offer, phase_1_id, now, mode) do
    media_run = offer.media_run

    if is_nil(media_run) or is_nil(phase_1_id) do
      :unchanged
    else
      {phase1_count, last_phase1_at} = phase1_collect_stats(offer.id, phase_1_id)
      max_banners = media_run.maximum_banner_count
      retry_hours = media_run.banner_retry_buffer_hours

      cond do
        phase1_count == 0 ->
          :unchanged

        mode == :full and is_integer(max_banners) and phase1_count >= max_banners ->
          insert_banner_max_completion!(offer, phase_1_id, last_phase1_at || now)

          case OfferCompletion.finalize(offer.id, last_phase1_at || now) do
            {:ok, :already_finalized} -> :unchanged
            {:ok, _} -> :finalized
            {:error, _} -> :unchanged
          end

        is_integer(retry_hours) and retry_hours > 0 and not is_nil(last_phase1_at) ->
          pending_until =
            last_phase1_at
            |> NaiveDateTime.add(retry_hours * 3600, :second)
            |> NaiveDateTime.truncate(:second)

          if NaiveDateTime.compare(pending_until, now) == :gt do
            park_offer(offer.id, pending_until, now)
            :parked
          else
            :unchanged
          end

        true ->
          :unchanged
      end
    end
  end

  defp insert_banner_max_completion!(offer, phase_1_id, at) do
    at = NaiveDateTime.truncate(at, :second)

    %AdEvent{}
    |> AdEvent.changeset(%{
      offer_bid_amt: offer.offer_amt,
      is_throttled: offer.is_throttled,
      is_offer_complete: true,
      completion_kind: @completion_kind_banner_max,
      ip_address: "0.0.0.0",
      url: "sponster://banner_max",
      offer_id: offer.id,
      me_file_id: offer.me_file_id,
      campaign_id: offer.campaign_id,
      media_run_id: offer.media_run_id,
      media_piece_id: offer.media_piece_id,
      media_piece_phase_id: phase_1_id,
      target_band_id: offer.target_band_id,
      is_payable: false,
      offer_marketer_cost_amt: Decimal.new("0"),
      event_marketer_cost_amt: Decimal.new("0"),
      event_me_file_collect_amt: Decimal.new("0"),
      event_sponster_collect_amt: Decimal.new("0"),
      matching_tags_snapshot: offer.matching_tags_snapshot || %{}
    })
    |> Ecto.Changeset.put_change(:created_at, at)
    |> Ecto.Changeset.put_change(:updated_at, at)
    |> Repo.insert!()
  end

  defp park_offer(offer_id, pending_until, now) do
    from(o in Offer, where: o.id == ^offer_id)
    |> Repo.update_all(set: [is_current: false, pending_until: pending_until, updated_at: now])
  end

  defp latest_complete_event_at(offer_id) do
    from(ae in AdEvent,
      where: ae.offer_id == ^offer_id and ae.is_offer_complete == true,
      order_by: [desc: ae.created_at],
      select: ae.created_at,
      limit: 1
    )
    |> Repo.one()
  end

  defp three_tap_phase_1_id do
    from(mpp in MediaPiecePhase,
      where: mpp.media_piece_type_id == 1,
      where: mpp.phase == 1,
      select: mpp.id,
      limit: 1
    )
    |> Repo.one()
  end

  defp phase1_collect_stats(offer_id, phase_1_id) do
    rows =
      from(ae in AdEvent,
        where: ae.offer_id == ^offer_id,
        where: ae.media_piece_phase_id == ^phase_1_id,
        where: ae.is_offer_complete == false,
        order_by: [desc: ae.created_at],
        select: ae.created_at
      )
      |> Repo.all()

    {length(rows), List.first(rows)}
  end

  @mark_batch_size 500

  @doc """
  Activates due pending offers for one MeFile (all unthrottled, plus throttled
  within its remaining cap) and updates its `next_activation_check_at`.
  """
  def activate_pending_for_me_file(me_file_id, now \\ nil) when is_integer(me_file_id) do
    now = now || NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    unthrottled = activate_unthrottled_for_me_file(me_file_id, now)
    %{activated: throttled} = activate_and_schedule_throttled_batch([me_file_id], now)
    unthrottled + throttled
  end

  @doc """
  Maximum concurrently active throttled PTP offers allowed per top-level ad
  category (`ad_categories.category_id`). Returns `nil` when disabled (`<= 0`).
  """
  def ptp_max_active_per_category do
    @ptp_max_active_per_category_key
    |> QSystem.get_global_variable_int(@default_ptp_max_active_per_category)
    |> normalize_max_per_category()
  end

  defp normalize_max_per_category(n) when is_integer(n) and n > 0, do: n
  defp normalize_max_per_category(_), do: nil

  @doc false
  def load_campaign_schedule(%NaiveDateTime{} = now, run_bounded \\ fn _step, fun -> fun.() end) do
    rows =
      run_bounded.("active campaigns lookup", fn ->
        from(c in Campaign,
          where: is_nil(c.deactivated_at),
          where: not is_nil(c.launched_at),
          where: is_nil(c.end_date) or c.end_date >= ^now,
          select: {c.id, c.start_date, c.end_date, c.is_ptp}
        )
        |> Repo.all()
      end)

    Enum.reduce(
      rows,
      %{
        live_ids: [],
        live_ptp_ids: [],
        ptp_ids: MapSet.new(),
        end_dates: %{},
        future_ids: [],
        future_ptp_ids: [],
        future_start_dates: %{},
        all_active_ids: []
      },
      fn {id, start_date, end_date, is_ptp}, acc ->
        acc = %{acc | all_active_ids: [id | acc.all_active_ids]}
        acc = if is_ptp, do: %{acc | ptp_ids: MapSet.put(acc.ptp_ids, id)}, else: acc

        if is_nil(start_date) or NaiveDateTime.compare(start_date, now) != :gt do
          end_dates = if end_date, do: Map.put(acc.end_dates, id, end_date), else: acc.end_dates
          live_ptp_ids = if is_ptp, do: [id | acc.live_ptp_ids], else: acc.live_ptp_ids

          %{
            acc
            | live_ids: [id | acc.live_ids],
              live_ptp_ids: live_ptp_ids,
              end_dates: end_dates
          }
        else
          future_ptp_ids = if is_ptp, do: [id | acc.future_ptp_ids], else: acc.future_ptp_ids

          %{
            acc
            | future_ids: [id | acc.future_ids],
              future_ptp_ids: future_ptp_ids,
              future_start_dates: Map.put(acc.future_start_dates, id, start_date)
          }
        end
      end
    )
  end

  @doc """
  Evaluates a batch of MeFiles in Postgres, activates due throttled offers
  within each MeFile's remaining cap (and per-category cap for PTP offers), and
  writes each MeFile's next `next_activation_check_at` timestamp (or clears it
  to `nil` when only an external event can open room).
  """
  def activate_and_schedule_throttled_batch(me_file_ids, now, opts \\ [])

  def activate_and_schedule_throttled_batch([], %NaiveDateTime{}, _opts) do
    %{activated: 0, open: 0, blocked: 0}
  end

  def activate_and_schedule_throttled_batch(me_file_ids, %NaiveDateTime{} = now, opts)
      when is_list(me_file_ids) do
    run_bounded = Keyword.get(opts, :run_bounded, fn _step, fun -> fun.() end)

    max_per_category =
      opts
      |> Keyword.get_lazy(:max_per_category, &ptp_max_active_per_category/0)
      |> normalize_max_per_category()

    campaign_schedule =
      case Keyword.get(opts, :campaign_schedule) do
        nil -> load_campaign_schedule(now, run_bounded)
        schedule -> schedule
      end

    states =
      throttled_batch_state(me_file_ids, campaign_schedule, max_per_category, now, run_bounded)

    open_states = Enum.filter(states, &(&1.remaining > 0))

    activation_summary =
      activate_open_throttled_states(
        open_states,
        campaign_schedule,
        max_per_category,
        now,
        run_bounded
      )

    reschedule_throttled_states(
      states,
      activation_summary,
      campaign_schedule,
      max_per_category,
      now,
      run_bounded
    )

    %{
      activated: activation_summary.activated,
      open: length(open_states),
      blocked: length(states) - length(open_states)
    }
  end

  @doc """
  Marks the given MeFiles due for a throttled activation check right now.
  """
  def mark_me_files_due_now(me_file_ids, now \\ nil)

  def mark_me_files_due_now([], _now), do: 0

  def mark_me_files_due_now(me_file_ids, now) when is_list(me_file_ids) do
    now = now || NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    me_file_ids
    |> Enum.uniq()
    |> Enum.chunk_every(@mark_batch_size)
    |> Enum.reduce(0, fn chunk, acc ->
      {count, _} =
        from(mf in MeFile,
          where: mf.id in ^chunk,
          where: is_nil(mf.next_activation_check_at) or mf.next_activation_check_at != ^now
        )
        |> Repo.update_all(set: [next_activation_check_at: now])

      acc + count
    end)
  end

  @doc """
  Schedules a throttled activation check at `due_at` for the given MeFiles
  without pushing back any already-earlier scheduled check.
  """
  def schedule_me_files_check_at([], _due_at), do: 0

  def schedule_me_files_check_at(me_file_ids, %NaiveDateTime{} = due_at)
      when is_list(me_file_ids) do
    due_at = NaiveDateTime.truncate(due_at, :second)

    me_file_ids
    |> Enum.uniq()
    |> Enum.chunk_every(@mark_batch_size)
    |> Enum.reduce(0, fn chunk, acc ->
      {count, _} =
        from(mf in MeFile,
          where: mf.id in ^chunk,
          where: is_nil(mf.next_activation_check_at) or mf.next_activation_check_at > ^due_at
        )
        |> Repo.update_all(set: [next_activation_check_at: due_at])

      acc + count
    end)
  end

  @doc """
  Marks MeFiles that hold offers for `campaign_id` due for a throttled
  activation check. Pass `current_only: true` when only removing live offers
  could open throttle room.
  """
  def mark_campaign_me_files_due_now(campaign_id, opts \\ []) when is_integer(campaign_id) do
    query =
      from(o in Offer,
        where: o.campaign_id == ^campaign_id,
        distinct: true,
        select: o.me_file_id
      )

    query =
      if Keyword.get(opts, :current_only, false) do
        where(query, [o], o.is_current == true)
      else
        query
      end

    query
    |> Repo.all()
    |> mark_me_files_due_now()
  end

  @doc false
  def compute_next_activation_check_at(info, %NaiveDateTime{} = now) do
    %{
      limit: limit,
      days: days,
      post_current: post_current,
      completed: completed,
      blocking_event_at: blocking_event_at,
      min_current_end_date: min_current_end_date,
      next_offer_due_at: next_offer_due_at
    } = info

    result =
      cond do
        limit <= 0 ->
          nil

        is_nil(next_offer_due_at) ->
          nil

        post_current < limit and (days == 0 or completed < limit) ->
          # Still has open room; remaining pending offers are due in the future.
          # Clamp strictly past `now` so a concurrent insert never loops a tick.
          later_of(next_offer_due_at, NaiveDateTime.add(now, 1, :second))

        post_current >= limit ->
          # Capped by live throttled offers; wait for an event or earliest end_date.
          case min_current_end_date do
            nil -> nil
            end_date -> later_of(NaiveDateTime.add(end_date, 1, :second), next_offer_due_at)
          end

        days > 0 and completed >= limit and not is_nil(blocking_event_at) ->
          # Capped by the throttle_days window; wake when the blocking event ages out.
          window_open_at = NaiveDateTime.add(blocking_event_at, days * 86_400 + 1, :second)
          later_of(window_open_at, next_offer_due_at)

        true ->
          nil
      end

    if result, do: NaiveDateTime.truncate(result, :second), else: nil
  end

  def throttle_settings(me_file_id) when is_integer(me_file_id) do
    me_file_id
    |> List.wrap()
    |> throttle_settings_for()
    |> Map.get(me_file_id, %{limit: 0, days: 0})
  end

  @doc """
  Total and current offer counts for many MeFiles, keyed by MeFile id.

  `current` counts only offers whose campaign is live now, matching what the
  MeFile sees and what the MeFile Inspector lists.
  """
  def offer_counts(me_file_ids) when is_list(me_file_ids) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    totals =
      from(o in Offer,
        where: o.me_file_id in ^me_file_ids,
        group_by: o.me_file_id,
        select: {o.me_file_id, count(o.id)}
      )
      |> Repo.all()

    current =
      from(o in Offer,
        join: c in assoc(o, :campaign),
        as: :campaign,
        where: o.me_file_id in ^me_file_ids and o.is_current == true,
        group_by: o.me_file_id,
        select: {o.me_file_id, count(o.id)}
      )
      |> CampaignFilters.live_now(now)
      |> Repo.all()
      |> Map.new()

    Map.new(totals, fn {me_file_id, total} ->
      {me_file_id, %{total: total, current: Map.get(current, me_file_id, 0)}}
    end)
  end

  @doc """
  Throttle settings for many MeFiles in one query, keyed by MeFile id.
  """
  def throttle_settings_for(me_file_ids) when is_list(me_file_ids) do
    from(mf in MeFile,
      where: mf.id in ^me_file_ids,
      select: {mf.id, %{limit: mf.throttle_ad_count, days: mf.throttle_days}}
    )
    |> Repo.all()
    |> Map.new()
  end

  def throttle_budget(me_file_id, now) when is_integer(me_file_id) do
    throttle_budget(me_file_id, now, throttle_settings(me_file_id))
  end

  def throttle_budget(me_file_id, now, %{limit: limit, days: days})
      when is_integer(me_file_id) do
    current = count_current_throttled_offers(me_file_id)

    completed =
      if days == 0 do
        0
      else
        count_completed_throttled_ads(me_file_id, window_start(now, days))
      end

    budget(limit, days, current, completed)
  end

  @doc """
  Throttle budgets for many MeFiles, keyed by MeFile id.

  MeFiles that share a count and a window are counted together. The rule is
  read once and passed into those queries, so each ad event does not look up
  its MeFile. A limit of 0 skips both counts. A days value of 0 skips the
  completed count. A MeFile whose live throttled offers already fill the limit
  also skips that count, because those ads cannot open another slot.
  """
  def throttle_budgets([], _now), do: %{}

  def throttle_budgets(me_file_ids, %NaiveDateTime{} = now) when is_list(me_file_ids) do
    settings = throttle_settings_for(me_file_ids)

    grouped =
      Enum.group_by(settings, fn {_id, rule} -> rule end, fn {id, _rule} -> id end)

    known =
      Enum.reduce(grouped, %{}, fn
        {%{limit: limit, days: days}, ids}, acc when is_integer(limit) and limit <= 0 ->
          Enum.reduce(ids, acc, fn id, acc ->
            Map.put(acc, id, budget(limit, days, 0, 0))
          end)

        {%{limit: limit, days: days}, ids}, acc ->
          current = current_throttled_counts(ids)

          completed =
            if days == 0 do
              %{}
            else
              ids
              |> Enum.filter(fn id -> Map.get(current, id, 0) < limit end)
              |> completed_throttled_counts(window_start(now, days))
            end

          Enum.reduce(ids, acc, fn id, acc ->
            Map.put(
              acc,
              id,
              budget(limit, days, Map.get(current, id, 0), Map.get(completed, id, 0))
            )
          end)
      end)

    Enum.reduce(me_file_ids, known, fn id, acc ->
      Map.put_new(acc, id, budget(0, 0, 0, 0))
    end)
  end

  defp window_start(now, days), do: NaiveDateTime.add(now, -days * 24 * 60 * 60, :second)

  defp budget(limit, days, current, completed) do
    %{
      limit: limit,
      days: days,
      current: current,
      completed: completed,
      remaining: max(0, limit - max(current, completed))
    }
  end

  defp current_throttled_counts(me_file_ids) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    # A few hundred ids, not a few thousand, so this count gives the connection
    # back before the shared pool's queue interval.
    me_file_ids
    |> Enum.chunk_every(100)
    |> Enum.reduce(%{}, fn ids, acc ->
      counts =
        from(o in Offer,
          join: c in assoc(o, :campaign),
          as: :campaign,
          where: o.me_file_id in ^ids,
          where: o.is_current == true,
          where: o.is_throttled == true,
          group_by: o.me_file_id,
          select: {o.me_file_id, count(o.id)}
        )
        |> CampaignFilters.live_now(now)
        |> Repo.all()

      Map.merge(acc, Map.new(counts))
    end)
  end

  # `since` is the rule's window, the same instant for every MeFile in the chunk.
  defp completed_throttled_counts([], _since), do: %{}

  defp completed_throttled_counts(me_file_ids, since) do
    me_file_ids
    |> Enum.chunk_every(100)
    |> Enum.reduce(%{}, fn ids, acc ->
      counts =
        from(ae in AdEvent,
          where: ae.me_file_id in ^ids,
          where: ae.is_throttled == true,
          where: ae.created_at >= ^since,
          group_by: ae.me_file_id,
          select: {ae.me_file_id, count(ae.id)}
        )
        |> Repo.all()

      Map.merge(acc, Map.new(counts))
    end)
  end

  defp activate_unthrottled_for_me_file(me_file_id, now) do
    {count, _} =
      from(o in Offer,
        join: c in assoc(o, :campaign),
        as: :campaign,
        where: o.me_file_id == ^me_file_id,
        where: o.is_current == false,
        where: o.is_throttled == false,
        where: o.pending_until <= ^now
      )
      |> CampaignFilters.live_now(now)
      |> Repo.update_all(set: [is_current: true, updated_at: now])

    count
  end

  defp throttled_batch_state(me_file_ids, campaign_schedule, max_per_category, now, run_bounded) do
    me_file_rows =
      run_bounded.("throttled batch me_files", fn ->
        %{rows: rows} =
          Repo.query!(
            """
            SELECT id, next_activation_check_at, throttle_ad_count, throttle_days
            FROM me_files
            WHERE id = ANY($1::int[])
            """,
            [me_file_ids]
          )

        rows
      end)

    positive_limit_ids =
      for [id, _prev, lim, _days] <- me_file_rows, lim > 0, do: id

    current_by_me_file =
      fetch_current_throttled_stats(
        positive_limit_ids,
        campaign_schedule,
        max_per_category,
        run_bounded
      )

    needs_window_rows =
      for [id, _prev, lim, days] <- me_file_rows,
          lim > 0 and days > 0,
          cur = Map.get(current_by_me_file, id, empty_current_stats()),
          cur.count < lim,
          do: {id, lim, days}

    window_by_me_file = fetch_window_completions(needs_window_rows, now, run_bounded)

    Enum.map(me_file_rows, fn [me_file_id, prev_check_at, limit, days] ->
      cur = Map.get(current_by_me_file, me_file_id, empty_current_stats())
      {completed_count, blocking_event_at} = Map.get(window_by_me_file, me_file_id, {0, nil})
      remaining = max(0, limit - max(cur.count, completed_count))

      %{
        me_file_id: me_file_id,
        prev_check_at: prev_check_at,
        limit: limit,
        days: days,
        current_count: cur.count,
        completed_count: completed_count,
        remaining: remaining,
        min_current_end_date: cur.min_end,
        ptp_cat_counts: cur.ptp_cat_counts,
        ptp_cat_min_ends: cur.ptp_cat_min_ends,
        blocking_event_at: blocking_event_at
      }
    end)
  end

  defp empty_current_stats do
    %{count: 0, min_end: nil, ptp_cat_counts: %{}, ptp_cat_min_ends: %{}}
  end

  defp fetch_current_throttled_stats([], _campaign_schedule, _max_per_category, _run_bounded),
    do: %{}

  defp fetch_current_throttled_stats(
         _ids,
         %{live_ids: []},
         _max_per_category,
         _run_bounded
       ),
       do: %{}

  defp fetch_current_throttled_stats(
         me_file_ids,
         campaign_schedule,
         max_per_category,
         run_bounded
       ) do
    if is_integer(max_per_category) and campaign_schedule.live_ptp_ids != [] do
      rows =
        run_bounded.("throttled batch current offers", fn ->
          %{rows: rows} =
            Repo.query!(
              """
              SELECT o.me_file_id, o.campaign_id, #{@cat_key_sql} AS cat_key
              FROM offers o
              JOIN media_pieces mp ON mp.id = o.media_piece_id
              JOIN ad_categories ac ON ac.id = mp.ad_category_id
              WHERE o.me_file_id = ANY($1::int[])
                AND o.is_current = TRUE
                AND o.is_throttled = TRUE
                AND o.campaign_id = ANY($2::int[])
              """,
              [me_file_ids, campaign_schedule.live_ids]
            )

          rows
        end)

      Enum.reduce(rows, %{}, fn [me_file_id, campaign_id, cat_key], acc ->
        end_date = Map.get(campaign_schedule.end_dates, campaign_id)
        is_ptp? = MapSet.member?(campaign_schedule.ptp_ids, campaign_id)

        Map.update(
          acc,
          me_file_id,
          update_current_stats(empty_current_stats(), end_date, is_ptp?, cat_key),
          &update_current_stats(&1, end_date, is_ptp?, cat_key)
        )
      end)
    else
      rows =
        run_bounded.("throttled batch current offers", fn ->
          %{rows: rows} =
            Repo.query!(
              """
              SELECT o.me_file_id, o.campaign_id
              FROM offers o
              WHERE o.me_file_id = ANY($1::int[])
                AND o.is_current = TRUE
                AND o.is_throttled = TRUE
                AND o.campaign_id = ANY($2::int[])
              """,
              [me_file_ids, campaign_schedule.live_ids]
            )

          rows
        end)

      Enum.reduce(rows, %{}, fn [me_file_id, campaign_id], acc ->
        end_date = Map.get(campaign_schedule.end_dates, campaign_id)

        Map.update(
          acc,
          me_file_id,
          update_current_stats(empty_current_stats(), end_date, false, nil),
          &update_current_stats(&1, end_date, false, nil)
        )
      end)
    end
  end

  defp update_current_stats(stats, end_date, is_ptp?, cat_key) do
    ptp_cat_counts =
      if is_ptp? and not is_nil(cat_key) do
        Map.update(stats.ptp_cat_counts, cat_key, 1, &(&1 + 1))
      else
        stats.ptp_cat_counts
      end

    ptp_cat_min_ends =
      if is_ptp? and not is_nil(cat_key) and not is_nil(end_date) do
        Map.update(stats.ptp_cat_min_ends, cat_key, end_date, &earlier_non_nil(&1, end_date))
      else
        stats.ptp_cat_min_ends
      end

    %{
      stats
      | count: stats.count + 1,
        min_end: earlier_non_nil(stats.min_end, end_date),
        ptp_cat_counts: ptp_cat_counts,
        ptp_cat_min_ends: ptp_cat_min_ends
    }
  end

  defp fetch_window_completions([], _now, _run_bounded), do: %{}

  defp fetch_window_completions(needs_window_rows, now, run_bounded) do
    {ids, lims, days_list} =
      Enum.reduce(needs_window_rows, {[], [], []}, fn {id, lim, days}, {is, ls, ds} ->
        {[id | is], [lim | ls], [days | ds]}
      end)

    rows =
      run_bounded.("throttled batch window events", fn ->
        %{rows: rows} =
          Repo.query!(
            """
            SELECT
              nw.me_file_id,
              COALESCE(ev.completed_count, 0)::int AS completed_count,
              ev.blocking_event_at
            FROM unnest($1::int[], $2::int[], $3::int[]) AS nw(me_file_id, lim, days)
            LEFT JOIN LATERAL (
              SELECT
                COUNT(*)::int AS completed_count,
                MIN(recent.created_at) AS blocking_event_at
              FROM (
                SELECT ae.created_at
                FROM ad_events ae
                WHERE ae.me_file_id = nw.me_file_id
                  AND ae.is_throttled = TRUE
                  AND ae.created_at >= $4::timestamp - make_interval(days => nw.days)
                ORDER BY ae.created_at DESC
                LIMIT nw.lim
              ) recent
            ) ev ON TRUE
            """,
            [ids, lims, days_list, now]
          )

        rows
      end)

    Map.new(rows, fn [me_file_id, completed_count, blocking_event_at] ->
      {me_file_id, {completed_count, blocking_event_at}}
    end)
  end

  defp empty_activation_summary do
    %{
      activated: 0,
      by_me_file: %{},
      min_end_by_me_file: %{},
      ptp_cats_by_me_file: %{},
      ptp_min_end_by_me_file_cat: %{}
    }
  end

  defp activate_open_throttled_states(
         [],
         _campaign_schedule,
         _max_per_category,
         _now,
         _run_bounded
       ),
       do: empty_activation_summary()

  defp activate_open_throttled_states(
         _open_states,
         %{live_ids: []},
         _max_per_category,
         _now,
         _run_bounded
       ),
       do: empty_activation_summary()

  defp activate_open_throttled_states(
         open_states,
         campaign_schedule,
         max_per_category,
         now,
         run_bounded
       ) do
    picked =
      run_bounded.("throttled batch select", fn ->
        due_throttled_offers_within_budget(
          open_states,
          campaign_schedule,
          max_per_category,
          now
        )
      end)

    if picked == [] do
      empty_activation_summary()
    else
      offer_ids = Enum.map(picked, & &1.id)
      cat_by_offer_id = Map.new(picked, &{&1.id, &1.cat_key})

      {activated, updated_rows} =
        run_bounded.("throttled batch update", fn ->
          from(o in Offer,
            where: o.id in ^offer_ids and o.is_current == false,
            select: {o.id, o.me_file_id, o.campaign_id}
          )
          |> Repo.update_all(set: [is_current: true, updated_at: now])
        end)

      updated_rows
      |> Enum.frequencies_by(fn {_id, _me_file_id, campaign_id} -> campaign_id end)
      |> Enum.each(fn {campaign_id, count} ->
        CampaignPubSub.broadcast_offers_created(campaign_id, count)
      end)

      Enum.reduce(
        updated_rows,
        %{empty_activation_summary() | activated: activated},
        fn {offer_id, me_file_id, campaign_id}, acc ->
          end_date = Map.get(campaign_schedule.end_dates, campaign_id)
          cat_key = Map.get(cat_by_offer_id, offer_id)
          is_ptp? = MapSet.member?(campaign_schedule.ptp_ids, campaign_id)

          by_me_file = Map.update(acc.by_me_file, me_file_id, 1, &(&1 + 1))

          min_end_by_me_file =
            if end_date do
              Map.update(
                acc.min_end_by_me_file,
                me_file_id,
                end_date,
                &earlier_non_nil(&1, end_date)
              )
            else
              acc.min_end_by_me_file
            end

          ptp_cats_by_me_file =
            if is_ptp? and not is_nil(cat_key) do
              Map.update(acc.ptp_cats_by_me_file, me_file_id, %{cat_key => 1}, fn cats ->
                Map.update(cats, cat_key, 1, &(&1 + 1))
              end)
            else
              acc.ptp_cats_by_me_file
            end

          ptp_min_end_by_me_file_cat =
            if is_ptp? and not is_nil(cat_key) and not is_nil(end_date) do
              Map.update(
                acc.ptp_min_end_by_me_file_cat,
                me_file_id,
                %{cat_key => end_date},
                fn ends ->
                  Map.update(ends, cat_key, end_date, &earlier_non_nil(&1, end_date))
                end
              )
            else
              acc.ptp_min_end_by_me_file_cat
            end

          %{
            acc
            | by_me_file: by_me_file,
              min_end_by_me_file: min_end_by_me_file,
              ptp_cats_by_me_file: ptp_cats_by_me_file,
              ptp_min_end_by_me_file_cat: ptp_min_end_by_me_file_cat
          }
        end
      )
    end
  end

  defp due_throttled_offers_within_budget(open_states, campaign_schedule, max_per_category, now)
       when is_integer(max_per_category) and campaign_schedule.live_ptp_ids != [] do
    {me_file_ids, remaining_counts, cat_counts_json} =
      Enum.reduce(open_states, {[], [], []}, fn state, {ids, rems, jsons} ->
        {[state.me_file_id | ids], [state.remaining | rems],
         [Jason.encode!(state.ptp_cat_counts) | jsons]}
      end)

    %{rows: rows} =
      Repo.query!(
        """
        SELECT picked.id, picked.me_file_id, picked.campaign_id, picked.cat_key
        FROM unnest($1::int[], $2::int[], $3::text[]) AS lim(me_file_id, remaining, cat_counts_json)
        JOIN LATERAL (
          WITH eligible AS (
            SELECT
              o.id,
              o.me_file_id,
              o.campaign_id,
              o.pending_until,
              (o.campaign_id = ANY($5::int[])) AS is_ptp,
              #{@cat_key_sql} AS cat_key,
              lim.cat_counts_json::jsonb AS cat_counts
            FROM offers o
            JOIN media_pieces mp ON mp.id = o.media_piece_id
            JOIN ad_categories ac ON ac.id = mp.ad_category_id
            WHERE o.me_file_id = lim.me_file_id
              AND o.is_current = FALSE
              AND o.is_throttled = TRUE
              AND o.pending_until <= $4
              AND o.campaign_id = ANY($6::int[])
          ),
          filtered AS (
            SELECT
              e.id,
              e.me_file_id,
              e.campaign_id,
              e.pending_until,
              e.is_ptp,
              e.cat_key,
              CASE
                WHEN e.is_ptp THEN COALESCE((e.cat_counts ->> e.cat_key)::int, 0)
                ELSE 0
              END AS cur_cat_count
            FROM eligible e
            WHERE NOT e.is_ptp
               OR COALESCE((e.cat_counts ->> e.cat_key)::int, 0) < $7
          ),
          ranked AS (
            SELECT
              f.id,
              f.me_file_id,
              f.campaign_id,
              f.pending_until,
              f.is_ptp,
              f.cat_key,
              CASE
                WHEN f.is_ptp THEN
                  f.cur_cat_count + ROW_NUMBER() OVER (
                    PARTITION BY f.is_ptp, f.cat_key
                    ORDER BY f.pending_until ASC, f.id ASC
                  )
                ELSE 0
              END AS effective_slot
            FROM filtered f
          )
          SELECT r.id, r.me_file_id, r.campaign_id, r.cat_key
          FROM ranked r
          WHERE NOT r.is_ptp OR r.effective_slot <= $7
          ORDER BY r.effective_slot ASC, r.pending_until ASC, r.id ASC
          LIMIT lim.remaining
        ) AS picked ON TRUE
        """,
        [
          me_file_ids,
          remaining_counts,
          cat_counts_json,
          now,
          campaign_schedule.live_ptp_ids,
          campaign_schedule.live_ids,
          max_per_category
        ]
      )

    Enum.map(rows, fn [id, me_file_id, campaign_id, cat_key] ->
      %{id: id, me_file_id: me_file_id, campaign_id: campaign_id, cat_key: cat_key}
    end)
  end

  defp due_throttled_offers_within_budget(open_states, campaign_schedule, _max_per_category, now) do
    {me_file_ids, remaining_counts} =
      Enum.reduce(open_states, {[], []}, fn state, {ids, rems} ->
        {[state.me_file_id | ids], [state.remaining | rems]}
      end)

    %{rows: rows} =
      Repo.query!(
        """
        SELECT picked.id, picked.me_file_id, picked.campaign_id
        FROM unnest($1::int[], $2::int[]) AS lim(me_file_id, remaining)
        JOIN LATERAL (
          SELECT o.id, o.me_file_id, o.campaign_id
          FROM offers o
          WHERE o.me_file_id = lim.me_file_id
            AND o.is_current = FALSE
            AND o.is_throttled = TRUE
            AND o.pending_until <= $3
            AND o.campaign_id = ANY($4::int[])
          ORDER BY o.pending_until ASC, o.id ASC
          LIMIT lim.remaining
        ) AS picked ON TRUE
        """,
        [me_file_ids, remaining_counts, now, campaign_schedule.live_ids]
      )

    Enum.map(rows, fn [id, me_file_id, campaign_id] ->
      %{id: id, me_file_id: me_file_id, campaign_id: campaign_id, cat_key: nil}
    end)
  end

  defp reschedule_throttled_states(
         states,
         activation_summary,
         campaign_schedule,
         max_per_category,
         now,
         run_bounded
       ) do
    enriched =
      Enum.map(states, fn state ->
        added = Map.get(activation_summary.by_me_file, state.me_file_id, 0)
        post_current = state.current_count + added

        min_end =
          earlier_non_nil(
            state.min_current_end_date,
            Map.get(activation_summary.min_end_by_me_file, state.me_file_id)
          )

        post_ptp_cat_counts =
          Map.merge(
            state.ptp_cat_counts,
            Map.get(activation_summary.ptp_cats_by_me_file, state.me_file_id, %{}),
            fn _cat, prev, add -> prev + add end
          )

        post_ptp_cat_min_ends =
          Map.merge(
            state.ptp_cat_min_ends,
            Map.get(activation_summary.ptp_min_end_by_me_file_cat, state.me_file_id, %{}),
            fn _cat, prev, add -> earlier_non_nil(prev, add) end
          )

        saturated_cats =
          if is_integer(max_per_category) do
            for {cat, cnt} <- post_ptp_cat_counts, cnt >= max_per_category, do: cat
          else
            []
          end

        expiring_saturated_cats =
          for cat <- saturated_cats,
              end_date = Map.get(post_ptp_cat_min_ends, cat),
              not is_nil(end_date),
              into: %{},
              do: {cat, end_date}

        %{
          state: state,
          post_current: post_current,
          min_end: min_end,
          saturated_cats: saturated_cats,
          expiring_saturated_cats: expiring_saturated_cats
        }
      end)

    # MeFiles with limit <= 0 or already capped by open-ended live offers
    # always resolve to `nil`, so skip reading pending offers for them.
    {category_aware_entries, simple_ids} =
      Enum.reduce(enriched, {[], []}, fn entry, {cat_acc, simple_acc} ->
        %{state: state, post_current: post_current, min_end: min_end, saturated_cats: sat} = entry

        cond do
          state.limit <= 0 ->
            {cat_acc, simple_acc}

          post_current >= state.limit and is_nil(min_end) ->
            {cat_acc, simple_acc}

          # Open-room MeFiles with saturated PTP categories must ignore pending
          # offers in those categories so they don't wake every 5-minute tick.
          sat != [] and post_current < state.limit and
              (state.days == 0 or state.completed_count < state.limit) ->
            {[entry | cat_acc], simple_acc}

          true ->
            {cat_acc, [state.me_file_id | simple_acc]}
        end
      end)

    simple_due =
      fetch_next_pending_throttled_due_at(simple_ids, campaign_schedule, run_bounded)

    category_aware_due =
      fetch_next_pending_throttled_due_at_category_aware(
        category_aware_entries,
        campaign_schedule,
        run_bounded
      )

    next_due_by_me_file = Map.merge(simple_due, category_aware_due)

    updates =
      Enum.reduce(enriched, [], fn %{state: state, post_current: post_current, min_end: min_end},
                                   acc ->
        next_check_at =
          compute_next_activation_check_at(
            %{
              limit: state.limit,
              days: state.days,
              post_current: post_current,
              completed: state.completed_count,
              blocking_event_at: state.blocking_event_at,
              min_current_end_date: min_end,
              next_offer_due_at: Map.get(next_due_by_me_file, state.me_file_id)
            },
            now
          )

        if state.prev_check_at != next_check_at do
          [{state.me_file_id, state.prev_check_at, next_check_at} | acc]
        else
          acc
        end
      end)

    write_next_activation_checks(updates, run_bounded)
  end

  defp fetch_next_pending_throttled_due_at_category_aware([], _campaign_schedule, _run_bounded),
    do: %{}

  defp fetch_next_pending_throttled_due_at_category_aware(
         _entries,
         %{all_active_ids: []},
         _run_bounded
       ),
       do: %{}

  defp fetch_next_pending_throttled_due_at_category_aware(
         entries,
         campaign_schedule,
         run_bounded
       ) do
    {ids, sat_jsons} =
      Enum.reduce(entries, {[], []}, fn entry, {is, js} ->
        sat_map = Map.new(entry.saturated_cats, &{&1, true})
        {[entry.state.me_file_id | is], [Jason.encode!(sat_map) | js]}
      end)

    live_due =
      if campaign_schedule.live_ids == [] do
        %{}
      else
        run_bounded.("throttled batch next due (category-aware)", fn ->
          %{rows: rows} =
            Repo.query!(
              """
              SELECT mf.me_file_id, picked.pending_until
              FROM unnest($1::int[], $2::text[]) AS mf(me_file_id, sat_json)
              JOIN LATERAL (
                SELECT o.pending_until
                FROM offers o
                JOIN media_pieces mp ON mp.id = o.media_piece_id
                JOIN ad_categories ac ON ac.id = mp.ad_category_id
                WHERE o.me_file_id = mf.me_file_id
                  AND o.is_current = FALSE
                  AND o.is_throttled = TRUE
                  AND o.pending_until IS NOT NULL
                  AND o.campaign_id = ANY($3::int[])
                  AND (
                    NOT (o.campaign_id = ANY($4::int[]))
                    OR ((mf.sat_json::jsonb) ->> (#{@cat_key_sql})) IS NULL
                  )
                ORDER BY o.pending_until ASC, o.id ASC
                LIMIT 1
              ) AS picked ON TRUE
              """,
              [ids, sat_jsons, campaign_schedule.live_ids, campaign_schedule.live_ptp_ids]
            )

          Map.new(rows, fn [me_file_id, next_due] -> {me_file_id, next_due} end)
        end)
      end

    with_future =
      if campaign_schedule.future_ids == [] do
        live_due
      else
        future_rows =
          run_bounded.("throttled batch future next due (category-aware)", fn ->
            %{rows: rows} =
              Repo.query!(
                """
                SELECT o.me_file_id, o.campaign_id, MIN(o.pending_until)
                FROM unnest($1::int[], $2::text[]) AS mf(me_file_id, sat_json)
                JOIN offers o ON o.me_file_id = mf.me_file_id
                JOIN media_pieces mp ON mp.id = o.media_piece_id
                JOIN ad_categories ac ON ac.id = mp.ad_category_id
                WHERE o.campaign_id = ANY($3::int[])
                  AND o.is_current = FALSE
                  AND o.is_throttled = TRUE
                  AND o.pending_until IS NOT NULL
                  AND (
                    NOT (o.campaign_id = ANY($4::int[]))
                    OR ((mf.sat_json::jsonb) ->> (#{@cat_key_sql})) IS NULL
                  )
                GROUP BY o.me_file_id, o.campaign_id
                """,
                [ids, sat_jsons, campaign_schedule.future_ids, campaign_schedule.future_ptp_ids]
              )

            rows
          end)

        Enum.reduce(future_rows, live_due, fn [me_file_id, campaign_id, min_pending_until], acc ->
          start_date = Map.fetch!(campaign_schedule.future_start_dates, campaign_id)
          effective_due = later_of(min_pending_until, start_date)
          Map.update(acc, me_file_id, effective_due, &earlier_non_nil(&1, effective_due))
        end)
      end

    expiring_entries = Enum.filter(entries, &(map_size(&1.expiring_saturated_cats) > 0))
    all_ptp_ids = MapSet.to_list(campaign_schedule.ptp_ids)

    if expiring_entries == [] or all_ptp_ids == [] do
      with_future
    else
      expiring_by_me_file =
        Map.new(expiring_entries, &{&1.state.me_file_id, &1.expiring_saturated_cats})

      {exp_ids, exp_jsons} =
        Enum.reduce(expiring_entries, {[], []}, fn entry, {is, js} ->
          exp_map = Map.new(entry.expiring_saturated_cats, fn {k, _dt} -> {k, true} end)
          {[entry.state.me_file_id | is], [Jason.encode!(exp_map) | js]}
        end)

      expiring_rows =
        run_bounded.("throttled batch expiring category next due", fn ->
          %{rows: rows} =
            Repo.query!(
              """
              SELECT o.me_file_id, o.campaign_id, #{@cat_key_sql} AS cat_key, MIN(o.pending_until)
              FROM unnest($1::int[], $2::text[]) AS mf(me_file_id, exp_json)
              JOIN offers o ON o.me_file_id = mf.me_file_id
              JOIN media_pieces mp ON mp.id = o.media_piece_id
              JOIN ad_categories ac ON ac.id = mp.ad_category_id
              WHERE o.campaign_id = ANY($3::int[])
                AND o.is_current = FALSE
                AND o.is_throttled = TRUE
                AND o.pending_until IS NOT NULL
                AND ((mf.exp_json::jsonb) ->> (#{@cat_key_sql})) IS NOT NULL
              GROUP BY o.me_file_id, o.campaign_id, 3
              """,
              [exp_ids, exp_jsons, all_ptp_ids]
            )

          rows
        end)

      Enum.reduce(
        expiring_rows,
        with_future,
        fn [me_file_id, campaign_id, cat_key, min_pending_until], acc ->
          offer_due =
            case Map.get(campaign_schedule.future_start_dates, campaign_id) do
              nil -> min_pending_until
              start_date -> later_of(min_pending_until, start_date)
            end

          cat_end = expiring_by_me_file |> Map.fetch!(me_file_id) |> Map.fetch!(cat_key)
          effective_due = later_of(NaiveDateTime.add(cat_end, 1, :second), offer_due)
          Map.update(acc, me_file_id, effective_due, &earlier_non_nil(&1, effective_due))
        end
      )
    end
  end

  defp fetch_next_pending_throttled_due_at([], _campaign_schedule, _run_bounded), do: %{}
  defp fetch_next_pending_throttled_due_at(_ids, %{all_active_ids: []}, _run_bounded), do: %{}

  defp fetch_next_pending_throttled_due_at(me_file_ids, campaign_schedule, run_bounded) do
    live_due =
      if campaign_schedule.live_ids == [] do
        %{}
      else
        run_bounded.("throttled batch next due", fn ->
          %{rows: rows} =
            Repo.query!(
              """
              SELECT mf.me_file_id, picked.pending_until
              FROM unnest($1::int[]) AS mf(me_file_id)
              JOIN LATERAL (
                SELECT o.pending_until
                FROM offers o
                WHERE o.me_file_id = mf.me_file_id
                  AND o.is_current = FALSE
                  AND o.is_throttled = TRUE
                  AND o.pending_until IS NOT NULL
                  AND o.campaign_id = ANY($2::int[])
                ORDER BY o.pending_until ASC, o.id ASC
                LIMIT 1
              ) AS picked ON TRUE
              """,
              [me_file_ids, campaign_schedule.live_ids]
            )

          Map.new(rows, fn [me_file_id, next_due] -> {me_file_id, next_due} end)
        end)
      end

    if campaign_schedule.future_ids == [] do
      live_due
    else
      future_rows =
        run_bounded.("throttled batch future next due", fn ->
          %{rows: rows} =
            Repo.query!(
              """
              SELECT o.me_file_id, o.campaign_id, MIN(o.pending_until)
              FROM offers o
              WHERE o.campaign_id = ANY($1::int[])
                AND o.me_file_id = ANY($2::int[])
                AND o.is_current = FALSE
                AND o.is_throttled = TRUE
                AND o.pending_until IS NOT NULL
              GROUP BY o.me_file_id, o.campaign_id
              """,
              [campaign_schedule.future_ids, me_file_ids]
            )

          rows
        end)

      Enum.reduce(future_rows, live_due, fn [me_file_id, campaign_id, min_pending_until], acc ->
        start_date = Map.fetch!(campaign_schedule.future_start_dates, campaign_id)
        effective_due = later_of(min_pending_until, start_date)
        Map.update(acc, me_file_id, effective_due, &earlier_non_nil(&1, effective_due))
      end)
    end
  end

  defp write_next_activation_checks([], _run_bounded), do: :ok

  defp write_next_activation_checks(updates, run_bounded) do
    {ids, prev_checks, next_checks} =
      Enum.reduce(updates, {[], [], []}, fn {id, prev, next}, {ids, prevs, nexts} ->
        {[id | ids], [prev | prevs], [next | nexts]}
      end)

    run_bounded.("throttled batch schedule update", fn ->
      Repo.query!(
        """
        UPDATE me_files AS mf
        SET next_activation_check_at = v.next_check_at
        FROM unnest($1::int[], $2::timestamp[], $3::timestamp[]) AS v(id, prev_check_at, next_check_at)
        WHERE mf.id = v.id
          AND mf.next_activation_check_at IS NOT DISTINCT FROM v.prev_check_at
          AND mf.next_activation_check_at IS DISTINCT FROM v.next_check_at
        """,
        [ids, prev_checks, next_checks]
      )
    end)

    :ok
  end

  defp later_of(%NaiveDateTime{} = a, %NaiveDateTime{} = b) do
    if NaiveDateTime.compare(a, b) == :gt, do: a, else: b
  end

  defp earlier_non_nil(nil, b), do: b
  defp earlier_non_nil(a, nil), do: a

  defp earlier_non_nil(%NaiveDateTime{} = a, %NaiveDateTime{} = b) do
    if NaiveDateTime.compare(a, b) == :lt, do: a, else: b
  end

  defp count_current_throttled_offers(me_file_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file_id,
      where: o.is_current == true,
      where: o.is_throttled == true,
      select: count(o.id)
    )
    |> CampaignFilters.live_now(now)
    |> Repo.one()
  end

  defp count_completed_throttled_ads(me_file_id, since_date) do
    from(ae in AdEvent,
      where: ae.me_file_id == ^me_file_id,
      where: ae.is_throttled == true,
      where: ae.created_at >= ^since_date,
      select: count(ae.id)
    )
    |> Repo.one()
  end
end
