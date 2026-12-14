defmodule Qlarius.Jobs.ReconcileOffersForMeFileWorkerTest do
  use Qlarius.DataCase, async: true

  import Ecto.Query

  alias Qlarius.Accounts.Marketer
  alias Qlarius.Jobs.ReconcileOffersForMeFileWorker
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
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

  alias Qlarius.Sponster.Offer
  alias Qlarius.Sponster.Offers
  alias Qlarius.YouData.MeFiles.MeFile

  test "does not create offers for draft (unlaunched) campaigns, but does for launched campaigns" do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    me_file = Repo.insert!(%MeFile{})
    marketer = Repo.insert!(Marketer.changeset(%Marketer{}, %{business_name: "M #{uniq()}"}))

    ensure_three_tap_type!(now)
    category = insert_category!()
    piece = insert_three_tap_piece!(marketer.id, category.id)
    sequence = insert_sequence!(marketer.id)
    run = insert_run!(marketer.id, sequence.id, piece.id)
    target = insert_target!(marketer.id)
    band = insert_band!(target.id)

    draft_campaign =
      insert_campaign!(%{
        marketer_id: marketer.id,
        target_id: target.id,
        media_sequence_id: sequence.id,
        title: "Draft #{uniq()}",
        start_date: now,
        launched_at: nil,
        is_payable: true,
        is_throttled: false
      })

    Repo.insert!(
      Bid.changeset(%Bid{}, %{
        campaign_id: draft_campaign.id,
        media_run_id: run.id,
        target_band_id: band.id,
        offer_amt: Decimal.new("0.21"),
        marketer_cost_amt: Decimal.new("0.30")
      })
    )

    Repo.insert!(
      TargetPopulation.changeset(%TargetPopulation{}, %{
        me_file_id: me_file.id,
        target_band_id: band.id,
        matching_tags_snapshot: %{tags: []}
      })
    )

    assert :ok =
             ReconcileOffersForMeFileWorker.perform(%Oban.Job{
               args: %{"me_file_id" => me_file.id}
             })

    refute Repo.exists?(
             from(o in Offer,
               where: o.campaign_id == ^draft_campaign.id and o.me_file_id == ^me_file.id
             )
           )

    launched_campaign =
      draft_campaign
      |> Ecto.Changeset.change(%{launched_at: now})
      |> Repo.update!()

    assert :ok =
             ReconcileOffersForMeFileWorker.perform(%Oban.Job{
               args: %{"me_file_id" => me_file.id}
             })

    assert Repo.exists?(
             from(o in Offer,
               where: o.campaign_id == ^launched_campaign.id and o.me_file_id == ^me_file.id
             )
           )
  end

  describe "throttled offers" do
    test "creates every eligible offer and marks only throttle_ad_count current" do
      me_file = setup_throttled_bids!(4, throttle_ad_count: 2)

      assert :ok =
               ReconcileOffersForMeFileWorker.perform(%Oban.Job{
                 args: %{"me_file_id" => me_file.id}
               })

      assert %{total: 4, current: 2} = counts(me_file)
    end

    test "reset_for_me_file rebuilds every offer with the throttle applied" do
      me_file = setup_throttled_bids!(4, throttle_ad_count: 3)

      ReconcileOffersForMeFileWorker.perform(%Oban.Job{args: %{"me_file_id" => me_file.id}})

      Repo.update_all(from(o in Offer, where: o.me_file_id == ^me_file.id),
        set: [is_current: false]
      )

      assert {:ok, %{deleted: 4, created: 4, current: 3}} = Offers.reset_for_me_file(me_file.id)
      assert %{total: 4, current: 3} = counts(me_file)
    end

    test "existing MeFile activates newly matched throttled and unthrottled offers inline after tag changes" do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      me_file = Repo.insert!(%MeFile{throttle_ad_count: 3, throttle_days: 7})
      marketer = Repo.insert!(Marketer.changeset(%Marketer{}, %{business_name: "M #{uniq()}"}))

      ensure_three_tap_type!(now)
      category = insert_category!()
      sequence = insert_sequence!(marketer.id)

      # Existing offer from an earlier tag match (so me_file is NOT a brand-new user)
      band_a = insert_band!(insert_target!(marketer.id).id)

      campaign_a =
        insert_campaign!(%{
          marketer_id: marketer.id,
          target_id: band_a.target_id,
          media_sequence_id: sequence.id,
          title: "Initial #{uniq()}",
          start_date: now,
          launched_at: now,
          is_payable: true,
          is_throttled: true
        })

      run_a =
        insert_run!(
          marketer.id,
          sequence.id,
          insert_three_tap_piece!(marketer.id, category.id).id
        )

      insert_bid!(campaign_a.id, run_a.id, band_a.id)
      insert_population!(me_file.id, band_a.id)

      assert :ok =
               ReconcileOffersForMeFileWorker.perform(%Oban.Job{
                 args: %{"me_file_id" => me_file.id}
               })

      assert %{total: 1, current: 1} = counts(me_file)

      # User adds new tags matching 4 more throttled offers and 2 unthrottled offers.
      band_b = insert_band!(insert_target!(marketer.id).id)

      throttled_campaign_b =
        insert_campaign!(%{
          marketer_id: marketer.id,
          target_id: band_b.target_id,
          media_sequence_id: sequence.id,
          title: "Pet Throttled #{uniq()}",
          start_date: now,
          launched_at: now,
          is_payable: true,
          is_throttled: true
        })

      unthrottled_campaign_b =
        insert_campaign!(%{
          marketer_id: marketer.id,
          target_id: band_b.target_id,
          media_sequence_id: sequence.id,
          title: "Pet Unthrottled #{uniq()}",
          start_date: now,
          launched_at: now,
          is_payable: true,
          is_throttled: false
        })

      for _ <- 1..4 do
        run =
          insert_run!(
            marketer.id,
            sequence.id,
            insert_three_tap_piece!(marketer.id, category.id).id
          )

        insert_bid!(throttled_campaign_b.id, run.id, band_b.id)
      end

      for _ <- 1..2 do
        run =
          insert_run!(
            marketer.id,
            sequence.id,
            insert_three_tap_piece!(marketer.id, category.id).id
          )

        insert_bid!(unthrottled_campaign_b.id, run.id, band_b.id)
      end

      insert_population!(me_file.id, band_b.id)

      assert :ok =
               ReconcileOffersForMeFileWorker.perform(%Oban.Job{
                 args: %{"me_file_id" => me_file.id}
               })

      throttled_current =
        Repo.aggregate(
          from(o in Offer,
            where: o.me_file_id == ^me_file.id and o.is_throttled == true and o.is_current == true
          ),
          :count
        )

      unthrottled_current =
        Repo.aggregate(
          from(o in Offer,
            where:
              o.me_file_id == ^me_file.id and o.is_throttled == false and o.is_current == true
          ),
          :count
        )

      # 1 existing + 2 newly activated = cap of 3 throttled; all 2 unthrottled live immediately.
      assert throttled_current == 3
      assert unthrottled_current == 2
      assert %{total: 7, current: 5} = counts(me_file)
      assert is_nil(Repo.get!(MeFile, me_file.id).next_activation_check_at)
    end

    test "inline activation respects completed throttled events in the throttle_days window" do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      me_file = Repo.insert!(%MeFile{throttle_ad_count: 2, throttle_days: 7})
      marketer = Repo.insert!(Marketer.changeset(%Marketer{}, %{business_name: "M #{uniq()}"}))

      ensure_three_tap_type!(now)
      category = insert_category!()
      sequence = insert_sequence!(marketer.id)
      band = insert_band!(insert_target!(marketer.id).id)

      campaign =
        insert_campaign!(%{
          marketer_id: marketer.id,
          target_id: band.target_id,
          media_sequence_id: sequence.id,
          title: "Window Capped #{uniq()}",
          start_date: now,
          launched_at: now,
          is_payable: true,
          is_throttled: true
        })

      for _ <- 1..3 do
        run =
          insert_run!(
            marketer.id,
            sequence.id,
            insert_three_tap_piece!(marketer.id, category.id).id
          )

        insert_bid!(campaign.id, run.id, band.id)
      end

      insert_population!(me_file.id, band.id)

      older_event_at = NaiveDateTime.add(now, -2 * 86_400, :second)
      newer_event_at = NaiveDateTime.add(now, -1 * 86_400, :second)
      phase_1_id = ensure_phase_1!()

      sample_run =
        insert_run!(
          marketer.id,
          sequence.id,
          insert_three_tap_piece!(marketer.id, category.id).id
        )

      for at <- [older_event_at, newer_event_at] do
        %AdEvent{}
        |> AdEvent.changeset(%{
          me_file_id: me_file.id,
          campaign_id: campaign.id,
          offer_id: uniq(),
          media_run_id: sample_run.id,
          media_piece_id: sample_run.media_piece_id,
          media_piece_phase_id: phase_1_id,
          target_band_id: band.id,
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
        |> Ecto.Changeset.put_change(:created_at, at)
        |> Ecto.Changeset.put_change(:updated_at, at)
        |> Repo.insert!()
      end

      assert :ok =
               ReconcileOffersForMeFileWorker.perform(%Oban.Job{
                 args: %{"me_file_id" => me_file.id}
               })

      assert %{total: 3, current: 0} = counts(me_file)

      expected_wake = NaiveDateTime.add(older_event_at, 7 * 86_400 + 1, :second)
      assert Repo.get!(MeFile, me_file.id).next_activation_check_at == expected_wake
    end

    test "removing an invalid live throttled offer activates a waiting pending offer inline" do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      me_file = Repo.insert!(%MeFile{throttle_ad_count: 1, throttle_days: 7})
      marketer = Repo.insert!(Marketer.changeset(%Marketer{}, %{business_name: "M #{uniq()}"}))

      ensure_three_tap_type!(now)
      category = insert_category!()
      sequence = insert_sequence!(marketer.id)
      band_a = insert_band!(insert_target!(marketer.id).id)
      band_b = insert_band!(insert_target!(marketer.id).id)

      campaign_a =
        insert_campaign!(%{
          marketer_id: marketer.id,
          target_id: band_a.target_id,
          media_sequence_id: sequence.id,
          title: "Removed Band #{uniq()}",
          start_date: now,
          launched_at: now,
          is_payable: true,
          is_throttled: true
        })

      campaign_b =
        insert_campaign!(%{
          marketer_id: marketer.id,
          target_id: band_b.target_id,
          media_sequence_id: sequence.id,
          title: "Waiting Band #{uniq()}",
          start_date: now,
          launched_at: now,
          is_payable: true,
          is_throttled: true
        })

      run_a =
        insert_run!(
          marketer.id,
          sequence.id,
          insert_three_tap_piece!(marketer.id, category.id).id
        )

      run_b =
        insert_run!(
          marketer.id,
          sequence.id,
          insert_three_tap_piece!(marketer.id, category.id).id
        )

      insert_bid!(campaign_a.id, run_a.id, band_a.id)
      insert_bid!(campaign_b.id, run_b.id, band_b.id)

      tp_a = insert_population!(me_file.id, band_a.id)
      insert_population!(me_file.id, band_b.id)

      assert :ok =
               ReconcileOffersForMeFileWorker.perform(%Oban.Job{
                 args: %{"me_file_id" => me_file.id}
               })

      assert %{total: 2, current: 1} = counts(me_file)

      # Ensure campaign_a's offer is the current one and campaign_b's is pending.
      Repo.update_all(
        from(o in Offer, where: o.me_file_id == ^me_file.id and o.campaign_id == ^campaign_a.id),
        set: [is_current: true]
      )

      Repo.update_all(
        from(o in Offer, where: o.me_file_id == ^me_file.id and o.campaign_id == ^campaign_b.id),
        set: [is_current: false]
      )

      # Tag removal drops me_file from band_a.
      Repo.delete!(tp_a)

      assert :ok =
               ReconcileOffersForMeFileWorker.perform(%Oban.Job{
                 args: %{"me_file_id" => me_file.id}
               })

      assert %{total: 1, current: 1} = counts(me_file)
      assert Repo.get_by!(Offer, me_file_id: me_file.id, campaign_id: campaign_b.id).is_current
    end

    test "caps PTP offers at 2 per top-level ad category across sequential tag reconciles" do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      me_file = Repo.insert!(%MeFile{throttle_ad_count: 6, throttle_days: 0})
      marketer = Repo.insert!(Marketer.changeset(%Marketer{}, %{business_name: "M #{uniq()}"}))
      ensure_three_tap_type!(now)
      sequence = insert_sequence!(marketer.id)

      # Reconcile 1: Pet tags match 5 PTP campaigns across different SP12 subcategories.
      pet_band = insert_band!(insert_target!(marketer.id).id)

      for _ <- 1..5 do
        cat = insert_category!("SP12")
        piece = insert_three_tap_piece!(marketer.id, cat.id)
        run = insert_run!(marketer.id, sequence.id, piece.id)

        camp =
          insert_campaign!(%{
            marketer_id: marketer.id,
            target_id: pet_band.target_id,
            media_sequence_id: sequence.id,
            title: "Pet PTP #{uniq()}",
            start_date: now,
            launched_at: now,
            is_ptp: true,
            is_payable: false,
            is_throttled: true
          })

        insert_bid!(camp.id, run.id, pet_band.id)
      end

      insert_population!(me_file.id, pet_band.id)

      assert :ok =
               ReconcileOffersForMeFileWorker.perform(%Oban.Job{
                 args: %{"me_file_id" => me_file.id}
               })

      assert %{total: 5, current: 2} = counts(me_file)

      # Reconcile 2: Later ESSENTIALS tag matches 3 Apparel (SP01) PTP campaigns -> 2 activate immediately.
      apparel_band = insert_band!(insert_target!(marketer.id).id)

      for _ <- 1..3 do
        cat = insert_category!("SP01")
        piece = insert_three_tap_piece!(marketer.id, cat.id)
        run = insert_run!(marketer.id, sequence.id, piece.id)

        camp =
          insert_campaign!(%{
            marketer_id: marketer.id,
            target_id: apparel_band.target_id,
            media_sequence_id: sequence.id,
            title: "Apparel PTP #{uniq()}",
            start_date: now,
            launched_at: now,
            is_ptp: true,
            is_payable: false,
            is_throttled: true
          })

        insert_bid!(camp.id, run.id, apparel_band.id)
      end

      insert_population!(me_file.id, apparel_band.id)

      assert :ok =
               ReconcileOffersForMeFileWorker.perform(%Oban.Job{
                 args: %{"me_file_id" => me_file.id}
               })

      assert %{total: 8, current: 4} = counts(me_file)
    end
  end

  defp insert_bid!(campaign_id, media_run_id, target_band_id) do
    Repo.insert!(
      Bid.changeset(%Bid{}, %{
        campaign_id: campaign_id,
        media_run_id: media_run_id,
        target_band_id: target_band_id,
        offer_amt: Decimal.new("0.21"),
        marketer_cost_amt: Decimal.new("0.30")
      })
    )
  end

  defp insert_population!(me_file_id, target_band_id) do
    Repo.insert!(
      TargetPopulation.changeset(%TargetPopulation{}, %{
        me_file_id: me_file_id,
        target_band_id: target_band_id,
        matching_tags_snapshot: %{tags: []}
      })
    )
  end

  defp setup_throttled_bids!(bid_count, throttle_ad_count: limit) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    me_file = Repo.insert!(%MeFile{throttle_ad_count: limit, throttle_days: 7})
    marketer = Repo.insert!(Marketer.changeset(%Marketer{}, %{business_name: "M #{uniq()}"}))

    ensure_three_tap_type!(now)
    category = insert_category!()
    sequence = insert_sequence!(marketer.id)
    target = insert_target!(marketer.id)
    band = insert_band!(target.id)

    campaign =
      insert_campaign!(%{
        marketer_id: marketer.id,
        target_id: target.id,
        media_sequence_id: sequence.id,
        title: "Throttled #{uniq()}",
        start_date: now,
        launched_at: now,
        is_payable: true,
        is_throttled: true
      })

    for _ <- 1..bid_count do
      piece = insert_three_tap_piece!(marketer.id, category.id)
      run = insert_run!(marketer.id, sequence.id, piece.id)

      Repo.insert!(
        Bid.changeset(%Bid{}, %{
          campaign_id: campaign.id,
          media_run_id: run.id,
          target_band_id: band.id,
          offer_amt: Decimal.new("0.21"),
          marketer_cost_amt: Decimal.new("0.30")
        })
      )
    end

    Repo.insert!(
      TargetPopulation.changeset(%TargetPopulation{}, %{
        me_file_id: me_file.id,
        target_band_id: band.id,
        matching_tags_snapshot: %{tags: []}
      })
    )

    me_file
  end

  defp counts(me_file) do
    Map.fetch!(Offers.offer_counts([me_file.id]), me_file.id)
  end

  defp insert_campaign!(attrs) do
    %Campaign{}
    |> Campaign.changeset(attrs)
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
  end

  defp insert_category!(category_id \\ "TEST") do
    n = System.unique_integer([:positive])
    row_id = "#{category_id}-" <> (n |> Integer.to_string() |> String.pad_leading(2, "0"))

    %AdCategory{}
    |> AdCategory.create_changeset(%{
      row_id: row_id,
      category_id: category_id,
      category_name: "Category #{category_id}",
      category_label: "Category #{category_id}",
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

  defp ensure_phase_1! do
    case Repo.get_by(MediaPiecePhase, media_piece_type_id: 1, phase: 1) do
      nil ->
        Repo.insert!(%MediaPiecePhase{
          media_piece_type_id: 1,
          phase: 1,
          name: "banner",
          is_final_phase: false,
          pay_to_me_file_fixed: Decimal.new("0.05"),
          pay_to_sponster_fixed: Decimal.new("0.05")
        }).id

      phase ->
        phase.id
    end
  end

  defp uniq, do: System.unique_integer([:positive])
end
