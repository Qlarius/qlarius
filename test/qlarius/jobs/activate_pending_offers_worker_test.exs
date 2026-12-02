defmodule Qlarius.Jobs.ActivatePendingOffersWorkerTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Accounts.Marketer

  alias Qlarius.Jobs.{
    ActivatePendingOffersWorker,
    CleanupInvalidOffersWorker,
    CreateInitialPendingOffersWorker
  }

  alias Qlarius.Repo
  alias Qlarius.Sponster.{AdEvent, Campaigns, Offer, OfferCompletion, Offers}
  alias Qlarius.Sponster.Ads.{AdCategory, MediaPiece, MediaPiecePhase, MediaPieceType}

  alias Qlarius.Sponster.Campaigns.{
    Bid,
    Campaign,
    MediaRun,
    MediaSequence,
    Target,
    TargetBand,
    TargetPopulation
  }

  alias Qlarius.YouData.MeFiles.MeFile

  describe "Offers.compute_next_activation_check_at/2" do
    test "covers every scheduling branch" do
      now = ~N[2026-12-02 12:00:00]
      future_offer = ~N[2026-12-02 18:00:00]
      past_offer = ~N[2026-12-02 11:00:00]

      base = %{
        limit: 3,
        days: 7,
        post_current: 0,
        completed: 0,
        blocking_event_at: nil,
        min_current_end_date: nil,
        next_offer_due_at: future_offer
      }

      # Limit 0 -> nil
      assert is_nil(Offers.compute_next_activation_check_at(%{base | limit: 0}, now))

      # No remaining pending offers -> nil
      assert is_nil(
               Offers.compute_next_activation_check_at(%{base | next_offer_due_at: nil}, now)
             )

      # Open room with future pending offer -> exact future due time
      assert Offers.compute_next_activation_check_at(base, now) == future_offer

      # Open room with due time <= now -> clamps to now + 1s so it never loops in the same second
      assert Offers.compute_next_activation_check_at(%{base | next_offer_due_at: past_offer}, now) ==
               ~N[2026-12-02 12:00:01]

      # Capped by current live offers with no end_date -> nil (only an event can free room)
      assert is_nil(
               Offers.compute_next_activation_check_at(
                 %{base | post_current: 3, next_offer_due_at: past_offer},
                 now
               )
             )

      # Capped by current live offers with an end_date -> later of (end_date + 1s, next_offer_due_at)
      assert Offers.compute_next_activation_check_at(
               %{
                 base
                 | post_current: 3,
                   min_current_end_date: ~N[2026-12-03 00:00:00],
                   next_offer_due_at: past_offer
               },
               now
             ) == ~N[2026-12-03 00:00:01]

      assert Offers.compute_next_activation_check_at(
               %{
                 base
                 | post_current: 3,
                   min_current_end_date: ~N[2026-12-02 15:00:00],
                   next_offer_due_at: future_offer
               },
               now
             ) == future_offer

      # Capped by throttle_days window -> later of (blocking_event_at + days + 1s, next_offer_due_at)
      blocking_at = ~N[2026-11-27 10:00:00]

      assert Offers.compute_next_activation_check_at(
               %{
                 base
                 | completed: 3,
                   blocking_event_at: blocking_at,
                   next_offer_due_at: past_offer
               },
               now
             ) == ~N[2026-12-04 10:00:01]
    end
  end

  describe "priority unthrottled pass" do
    test "activates unthrottled offers on every tick regardless of minute parity or capped throttled backlog" do
      # Minute 7 previously ran throttled first and could starve unthrottled offers.
      now = ~N[2026-12-02 12:07:00]
      ctx = build_context!(throttle_ad_count: 1, throttle_days: 7, now: now)

      # Cap the MeFile on throttled offers
      insert_throttled_event!(ctx, NaiveDateTime.add(now, -3_600, :second))

      throttled_offer =
        insert_offer!(ctx, %{
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -60, :second)
        })

      unthrottled_offers =
        for _ <- 1..3 do
          insert_offer!(ctx, %{
            media_run: insert_run!(ctx.marketer.id, ctx.sequence.id, ctx.piece.id),
            is_current: false,
            is_throttled: false,
            pending_until: NaiveDateTime.add(now, -60, :second)
          })
        end

      assert :ok = ActivatePendingOffersWorker.run(now)

      refute Repo.get!(Offer, throttled_offer.id).is_current
      assert Enum.all?(unthrottled_offers, &Repo.get!(Offer, &1.id).is_current)
    end
  end

  describe "next_activation_check_at scheduling and time rollovers" do
    test "window-capped MeFile wakes up exactly when the Nth-most-recent event ages out" do
      now = ~N[2026-12-02 12:00:00]
      ctx = build_context!(throttle_ad_count: 2, throttle_days: 7, now: now)

      # Insert 4 events in the window; with limit=2, the 2nd-most-recent event is the blocking one.
      _oldest = insert_throttled_event!(ctx, ~N[2026-11-26 08:00:00])
      _second = insert_throttled_event!(ctx, ~N[2026-11-27 09:00:00])
      blocking = insert_throttled_event!(ctx, ~N[2026-11-28 10:00:00])
      _newest = insert_throttled_event!(ctx, ~N[2026-11-30 11:00:00])

      offer_1 =
        insert_offer!(ctx, %{
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -3_600, :second)
        })

      offer_2 =
        insert_offer!(ctx, %{
          media_run: insert_run!(ctx.marketer.id, ctx.sequence.id, ctx.piece.id),
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -1_800, :second)
        })

      # First run triggers initial sweep, sees completed=2 (capped), sets exact wake time.
      assert :ok = ActivatePendingOffersWorker.run(now)
      refute Repo.get!(Offer, offer_1.id).is_current
      refute Repo.get!(Offer, offer_2.id).is_current

      expected_wake = NaiveDateTime.add(blocking.created_at, 7 * 86_400 + 1, :second)
      assert Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at == expected_wake

      # Just before rollover -> still capped.
      before_wake = NaiveDateTime.add(expected_wake, -1, :second)
      assert :ok = ActivatePendingOffersWorker.run(before_wake)
      refute Repo.get!(Offer, offer_1.id).is_current

      # At exact rollover -> blocking event aged out, so 1 offer activates and next wake shifts to newest + 7d + 1s.
      assert :ok = ActivatePendingOffersWorker.run(expected_wake)
      assert Repo.get!(Offer, offer_1.id).is_current
      refute Repo.get!(Offer, offer_2.id).is_current
    end

    test "current-capped MeFile with an ending campaign wakes up right after end_date" do
      now = ~N[2026-12-02 12:00:00]
      end_date = ~N[2026-12-02 14:00:00]
      ctx = build_context!(throttle_ad_count: 1, throttle_days: 0, now: now)

      ending_campaign = insert_campaign!(ctx, %{end_date: end_date, is_throttled: true})
      ongoing_campaign = insert_campaign!(ctx, %{end_date: nil, is_throttled: true})

      _live_offer =
        insert_offer!(ctx, %{
          campaign: ending_campaign,
          is_current: true,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -3_600, :second)
        })

      waiting_offer =
        insert_offer!(ctx, %{
          campaign: ongoing_campaign,
          media_run: insert_run!(ctx.marketer.id, ctx.sequence.id, ctx.piece.id),
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -60, :second)
        })

      assert :ok = ActivatePendingOffersWorker.run(now)
      refute Repo.get!(Offer, waiting_offer.id).is_current
      assert Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at == ~N[2026-12-02 14:00:01]

      assert :ok = ActivatePendingOffersWorker.run(~N[2026-12-02 14:00:01])
      assert Repo.get!(Offer, waiting_offer.id).is_current
      assert is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)
    end

    test "open-room MeFile with future pending_until or campaign start_date wakes on time" do
      now = ~N[2026-12-02 12:00:00]
      future_start = ~N[2026-12-02 15:30:00]
      ctx = build_context!(throttle_ad_count: 3, throttle_days: 7, now: now)

      future_campaign = insert_campaign!(ctx, %{start_date: future_start, is_throttled: true})

      offer =
        insert_offer!(ctx, %{
          campaign: future_campaign,
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -60, :second)
        })

      assert :ok = ActivatePendingOffersWorker.run(now)
      refute Repo.get!(Offer, offer.id).is_current
      assert Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at == future_start

      assert :ok = ActivatePendingOffersWorker.run(future_start)
      assert Repo.get!(Offer, offer.id).is_current
      assert is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)
    end

    test "picks the earliest wake time across live-campaign pending_until and future-start campaigns" do
      now = ~N[2026-12-02 12:00:00]
      live_pending_at = ~N[2026-12-02 18:00:00]
      future_start = ~N[2026-12-02 14:00:00]
      ctx = build_context!(throttle_ad_count: 3, throttle_days: 7, now: now)

      future_campaign = insert_campaign!(ctx, %{start_date: future_start, is_throttled: true})

      _later_live_offer =
        insert_offer!(ctx, %{
          is_current: false,
          is_throttled: true,
          pending_until: live_pending_at
        })

      earlier_future_offer =
        insert_offer!(ctx, %{
          campaign: future_campaign,
          media_run: insert_run!(ctx.marketer.id, ctx.sequence.id, ctx.piece.id),
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -60, :second)
        })

      assert :ok = ActivatePendingOffersWorker.run(now)
      assert Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at == future_start

      assert :ok = ActivatePendingOffersWorker.run(future_start)
      assert Repo.get!(Offer, earlier_future_offer.id).is_current
      assert Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at == live_pending_at
    end
  end

  describe "event marks wake MeFiles without waiting for the safety-net sweep" do
    test "OfferCompletion.finalize/2 marks the MeFile due so the next waiting offer activates immediately" do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      ctx = build_context!(throttle_ad_count: 1, throttle_days: 0, now: now)

      live_offer =
        insert_offer!(ctx, %{
          is_current: true,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -3_600, :second)
        })

      waiting_offer =
        insert_offer!(ctx, %{
          media_run: insert_run!(ctx.marketer.id, ctx.sequence.id, ctx.piece.id),
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -60, :second)
        })

      # Initial sweep clears next_activation_check_at (capped with no end_date).
      assert :ok = ActivatePendingOffersWorker.run(now)
      assert is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      # Complete the live offer; hook marks MeFile due.
      assert {:ok, _} = OfferCompletion.finalize(live_offer.id, now)
      assert not is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      # Next tick (well within the 6h sweep window) activates the waiting offer via the due queue.
      next_tick = NaiveDateTime.add(now, 300, :second)
      assert :ok = ActivatePendingOffersWorker.run(next_tick)
      assert Repo.get!(Offer, waiting_offer.id).is_current
    end

    test "MeFile.throttle_changeset/2 marks the MeFile due when cap is raised" do
      now = ~N[2026-12-02 12:00:00]
      ctx = build_context!(throttle_ad_count: 1, throttle_days: 7, now: now)

      _live_offer =
        insert_offer!(ctx, %{
          is_current: true,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -3_600, :second)
        })

      waiting_offer =
        insert_offer!(ctx, %{
          media_run: insert_run!(ctx.marketer.id, ctx.sequence.id, ctx.piece.id),
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -60, :second)
        })

      assert :ok = ActivatePendingOffersWorker.run(now)
      assert is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      Repo.update!(MeFile.throttle_changeset(ctx.me_file, %{throttle_ad_count: 2}))
      assert not is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      # Run after utc_now so the changeset's mark is <= tick time.
      next_tick =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(5, :second)
        |> NaiveDateTime.truncate(:second)

      assert :ok = ActivatePendingOffersWorker.run(next_tick)
      assert Repo.get!(Offer, waiting_offer.id).is_current
    end

    test "Campaigns.deactivate_campaign/1 frees live throttled slots and activates waiting offers" do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      ctx = build_context!(throttle_ad_count: 1, throttle_days: 0, now: now)

      other_campaign = insert_campaign!(ctx, %{is_throttled: true})

      _live_offer =
        insert_offer!(ctx, %{
          is_current: true,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -3_600, :second)
        })

      waiting_offer =
        insert_offer!(ctx, %{
          campaign: other_campaign,
          media_run: insert_run!(ctx.marketer.id, ctx.sequence.id, ctx.piece.id),
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -60, :second)
        })

      assert :ok = ActivatePendingOffersWorker.run(now)
      assert is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      assert {:ok, _} = Campaigns.deactivate_campaign(ctx.campaign)
      assert not is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      next_tick = NaiveDateTime.add(now, 5, :second)
      assert :ok = ActivatePendingOffersWorker.run(next_tick)
      assert Repo.get!(Offer, waiting_offer.id).is_current
    end

    test "CreateInitialPendingOffersWorker schedules throttled MeFiles and ignores unthrottled ones" do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      ctx = build_context!(throttle_ad_count: 2, throttle_days: 7, now: now)

      # Mark target populated and add bid + target population.
      Repo.update!(Ecto.Changeset.change(ctx.target, %{population_status: "populated"}))

      Repo.insert!(
        Bid.changeset(%Bid{}, %{
          campaign_id: ctx.campaign.id,
          media_run_id: ctx.media_run.id,
          target_band_id: ctx.band.id,
          offer_amt: Decimal.new("0.21"),
          marketer_cost_amt: Decimal.new("0.30")
        })
      )

      Repo.insert!(
        TargetPopulation.changeset(%TargetPopulation{}, %{
          me_file_id: ctx.me_file.id,
          target_band_id: ctx.band.id,
          matching_tags_snapshot: %{tags: []}
        })
      )

      # Finish initial sweep before campaign creates offers.
      assert :ok = ActivatePendingOffersWorker.run(now)
      assert is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      assert :ok =
               CreateInitialPendingOffersWorker.perform(%Oban.Job{
                 args: %{"campaign_id" => ctx.campaign.id}
               })

      assert not is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      next_tick = NaiveDateTime.add(now, 5, :second)
      assert :ok = ActivatePendingOffersWorker.run(next_tick)

      offer = Repo.get_by!(Offer, me_file_id: ctx.me_file.id, campaign_id: ctx.campaign.id)
      assert offer.is_current
    end

    test "CleanupInvalidOffersWorker marks MeFiles due when deleting a live throttled offer" do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      ctx = build_context!(throttle_ad_count: 1, throttle_days: 0, now: now)

      deactivated_campaign =
        insert_campaign!(ctx, %{
          is_throttled: true,
          deactivated_at: NaiveDateTime.add(now, -60, :second)
        })

      _stale_live_offer =
        insert_offer!(ctx, %{
          campaign: deactivated_campaign,
          is_current: true,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, -3_600, :second)
        })

      assert :ok = ActivatePendingOffersWorker.run(now)
      assert is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      assert :ok = CleanupInvalidOffersWorker.perform(%Oban.Job{args: %{}})
      assert not is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)
    end
  end

  describe "safety-net sweep and fairness" do
    test "safety-net sweep skips intermediate ticks and catches unscheduled offers after 6 hours" do
      now = ~N[2026-12-02 12:00:00]
      ctx = build_context!(throttle_ad_count: 2, throttle_days: 7, now: now)

      # Complete initial sweep with no offers yet.
      assert :ok = ActivatePendingOffersWorker.run(now)
      assert is_nil(Repo.get!(MeFile, ctx.me_file.id).next_activation_check_at)

      # Insert a throttled offer directly without any event mark (simulating missed write path).
      offer =
        insert_offer!(ctx, %{
          is_current: false,
          is_throttled: true,
          pending_until: NaiveDateTime.add(now, 60, :second)
        })

      # 1 hour later: due queue is empty and sweep isn't due yet.
      assert :ok = ActivatePendingOffersWorker.run(NaiveDateTime.add(now, 3_600, :second))
      refute Repo.get!(Offer, offer.id).is_current

      # 6 hours later: safety-net sweep runs and activates the offer.
      assert :ok = ActivatePendingOffersWorker.run(NaiveDateTime.add(now, 6 * 3_600, :second))
      assert Repo.get!(Offer, offer.id).is_current
    end

    test "reaches newly created high-id MeFiles fairly across all ids" do
      now = ~N[2026-12-02 12:00:00]

      contexts =
        for _ <- 1..15 do
          ctx = build_context!(throttle_ad_count: 1, throttle_days: 7, now: now)
          offer = insert_offer!(ctx, %{is_current: false, is_throttled: true, pending_until: now})
          {ctx, offer}
        end

      # Only mark the highest-id MeFile explicitly, simulating a fresh account created after others.
      {newest_ctx, newest_offer} = List.last(contexts)
      Offers.mark_me_files_due_now([newest_ctx.me_file.id], now)

      assert :ok = ActivatePendingOffersWorker.run(now)

      assert Repo.get!(Offer, newest_offer.id).is_current
      assert Enum.all?(contexts, fn {_ctx, offer} -> Repo.get!(Offer, offer.id).is_current end)
    end
  end

  defp build_context!(opts) do
    now = Keyword.fetch!(opts, :now)
    limit = Keyword.get(opts, :throttle_ad_count, 3)
    days = Keyword.get(opts, :throttle_days, 7)

    me_file = Repo.insert!(%MeFile{throttle_ad_count: limit, throttle_days: days})
    marketer = Repo.insert!(Marketer.changeset(%Marketer{}, %{business_name: "M #{uniq()}"}))
    ensure_three_tap_type!(now)
    category = insert_category!()
    piece = insert_three_tap_piece!(marketer.id, category.id)
    sequence = insert_sequence!(marketer.id)
    media_run = insert_run!(marketer.id, sequence.id, piece.id)
    target = insert_target!(marketer.id)
    band = insert_band!(target.id)

    campaign =
      %Campaign{
        marketer_id: marketer.id,
        target_id: target.id,
        media_sequence_id: sequence.id,
        title: "Camp #{uniq()}",
        start_date: NaiveDateTime.add(now, -3_600, :second),
        launched_at: NaiveDateTime.add(now, -3_600, :second),
        is_payable: true,
        is_throttled: true
      }
      |> Repo.insert!()

    %{
      me_file: me_file,
      marketer: marketer,
      category: category,
      piece: piece,
      sequence: sequence,
      media_run: media_run,
      target: target,
      band: band,
      campaign: campaign,
      now: now
    }
  end

  defp insert_campaign!(ctx, attrs) do
    defaults = %{
      marketer_id: ctx.marketer.id,
      target_id: ctx.target.id,
      media_sequence_id: ctx.sequence.id,
      title: "Camp #{uniq()}",
      start_date: NaiveDateTime.add(ctx.now, -3_600, :second),
      launched_at: NaiveDateTime.add(ctx.now, -3_600, :second),
      is_payable: true,
      is_throttled: true
    }

    struct!(Campaign, Map.merge(defaults, attrs))
    |> Repo.insert!()
  end

  defp insert_offer!(ctx, attrs) do
    campaign = Map.get(attrs, :campaign, ctx.campaign)
    media_run = Map.get(attrs, :media_run, ctx.media_run)

    %Offer{}
    |> Offer.changeset(%{
      campaign_id: campaign.id,
      me_file_id: ctx.me_file.id,
      media_run_id: media_run.id,
      media_piece_id: media_run.media_piece_id,
      target_band_id: ctx.band.id,
      offer_amt: Decimal.new("0.21"),
      marketer_cost_amt: Decimal.new("0.30"),
      pending_until: Map.get(attrs, :pending_until, ctx.now),
      is_payable: true,
      is_throttled: Map.get(attrs, :is_throttled, true),
      is_current: Map.get(attrs, :is_current, false),
      is_jobbed: false,
      matching_tags_snapshot: %{},
      ad_phase_count_to_complete: 2
    })
    |> Repo.insert!()
  end

  defp insert_throttled_event!(ctx, created_at) do
    phase_1 = Repo.get_by!(MediaPiecePhase, media_piece_type_id: 1, phase: 1)

    %AdEvent{}
    |> AdEvent.changeset(%{
      me_file_id: ctx.me_file.id,
      campaign_id: ctx.campaign.id,
      offer_id: uniq(),
      media_run_id: ctx.media_run.id,
      media_piece_id: ctx.media_run.media_piece_id,
      media_piece_phase_id: phase_1.id,
      target_band_id: ctx.band.id,
      is_payable: true,
      is_throttled: true,
      is_offer_complete: false,
      offer_bid_amt: Decimal.new("0.21"),
      offer_marketer_cost_amt: Decimal.new("0.30"),
      event_marketer_cost_amt: Decimal.new("0.10"),
      event_me_file_collect_amt: Decimal.new("0.05"),
      event_sponster_collect_amt: Decimal.new("0.05"),
      ip_address: "0.0.0.0",
      url: "https://example.com",
      matching_tags_snapshot: %{}
    })
    |> Ecto.Changeset.put_change(:created_at, created_at)
    |> Ecto.Changeset.put_change(:updated_at, created_at)
    |> Repo.insert!()
  end

  defp ensure_three_tap_type!(now) do
    unless Repo.get(MediaPieceType, 1) do
      Repo.insert!(%MediaPieceType{
        id: 1,
        name: "three_tap",
        desc: "3-tap",
        ad_phase_count_to_complete: 2,
        base_fee: Decimal.new("0.10"),
        markup_multiplier: Decimal.new("1.5"),
        created_at: now
      })
    end

    unless Repo.get_by(MediaPiecePhase, media_piece_type_id: 1, phase: 1) do
      Repo.insert!(%MediaPiecePhase{
        media_piece_type_id: 1,
        phase: 1,
        name: "banner",
        is_final_phase: false,
        pay_to_me_file_fixed: Decimal.new("0.05"),
        pay_to_sponster_fixed: Decimal.new("0.05")
      })
    end
  end

  defp insert_category! do
    n = uniq()
    row_id = "TEST-" <> (n |> Integer.to_string() |> String.pad_leading(2, "0"))

    %AdCategory{}
    |> AdCategory.create_changeset(%{
      row_id: row_id,
      category_id: "TEST",
      category_name: "Test",
      category_label: "Test",
      ad_label: "Cat #{n}",
      sales_channel_default: "local",
      sort_order: n,
      cohort: "legacy",
      active: true
    })
    |> Repo.insert!()
  end

  defp insert_three_tap_piece!(marketer_id, category_id) do
    %MediaPiece{}
    |> MediaPiece.changeset(%{
      title: "Ad #{uniq()}",
      body_copy: "Body #{uniq()}",
      media_piece_type_id: 1,
      ad_category_id: category_id,
      marketer_id: marketer_id,
      active: true,
      banner_image: "banner.png",
      display_url: "example.com",
      jump_url: "https://example.com/jump"
    })
    |> Repo.insert!()
  end

  defp insert_sequence!(marketer_id) do
    %MediaSequence{}
    |> MediaSequence.changeset(%{title: "Seq #{uniq()}", marketer_id: marketer_id})
    |> Repo.insert!()
  end

  defp insert_run!(marketer_id, sequence_id, piece_id) do
    %MediaRun{}
    |> MediaRun.changeset(%{
      marketer_id: marketer_id,
      media_sequence_id: sequence_id,
      media_piece_id: piece_id,
      is_active: true,
      sequence_start_phase: 1,
      sequence_end_phase: 2,
      frequency: 1,
      frequency_buffer_hours: 0
    })
    |> Repo.insert!()
  end

  defp insert_target!(marketer_id) do
    %Target{}
    |> Target.changeset(%{title: "Target #{uniq()}", marketer_id: marketer_id})
    |> Repo.insert!()
  end

  defp insert_band!(target_id) do
    %TargetBand{}
    |> TargetBand.changeset(%{target_id: target_id, is_bullseye: "1"})
    |> Repo.insert!()
  end

  defp uniq, do: System.unique_integer([:positive])
end
