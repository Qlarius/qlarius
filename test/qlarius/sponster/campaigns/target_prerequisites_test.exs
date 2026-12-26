defmodule Qlarius.Sponster.Campaigns.TargetPrerequisitesTest do
  use Qlarius.DataCase, async: true
  use Oban.Testing, repo: Qlarius.Repo

  import Qlarius.TargetingFixtures

  alias Qlarius.AdminApi
  alias Qlarius.Jobs.{PopulateTargetWorker, SyncMeFileToTargetPopulationsWorker}
  alias Qlarius.Sponster.{AdEvent, Offer, Offers}
  alias Qlarius.Sponster.Campaigns
  alias Qlarius.Sponster.Ads.ThreeTap

  alias Qlarius.Sponster.Campaigns.{
    AudienceBuilder,
    Target,
    TargetPopulation,
    TargetPrerequisites,
    Targets
  }

  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.Traits.TraitRelationship

  setup do
    owner = %{marketer_id: marketer_fixture().id}
    activities = parent_trait_fixture("Activities")
    golf = trait_fixture(activities, "Golf")
    mini_golf = trait_fixture(activities, "Mini golf")
    tennis = trait_fixture(activities, "Tennis")
    handicap = parent_trait_fixture("Golf handicap")
    answer = trait_fixture(handicap, "Under 20")
    set_opt_in!(handicap, true)
    link!(handicap, golf)
    link!(handicap, mini_golf)

    %{
      owner: owner,
      activities: activities,
      golf: golf,
      mini_golf: mini_golf,
      tennis: tennis,
      handicap: handicap,
      answer: answer,
      follow_on: trait_group_fixture(owner, [answer]),
      trigger: trait_group_fixture(owner, [golf, mini_golf]),
      unrelated: trait_group_fixture(owner, [tennis])
    }
  end

  test "requires a separate all-trigger Include group in each band", ctx do
    me_file_fixture([ctx.golf, ctx.answer, ctx.tennis])
    mixed = trait_group_fixture(ctx.owner, [ctx.golf, ctx.tennis])
    same = trait_group_fixture(ctx.owner, [ctx.answer, ctx.golf])
    anti = anti_trait_group_fixture(ctx.owner, [ctx.golf])
    anti_follow_on = anti_trait_group_fixture(ctx.owner, [ctx.answer])

    for {groups, issue} <- [
          {[ctx.follow_on], :missing_include_group},
          {[ctx.follow_on, mixed], :missing_include_group},
          {[ctx.follow_on, anti], :missing_include_group},
          {[same, ctx.trigger], :same_group_trigger},
          {[ctx.unrelated, anti_follow_on], :missing_include_group}
        ] do
      groups = Repo.preload(groups, :traits)

      assert {:error, {:target_prerequisite_violation, details}} =
               TargetPrerequisites.validate_bands([%{trait_groups: groups}])

      assert [%{issues: [%{issue: ^issue}]}] = details.offending_bands
      assert %{reach: 0} = Targets.reach_for_groups(Enum.map(groups, & &1.id))
    end

    target = target_fixture(ctx.owner, [[ctx.follow_on], [ctx.trigger, ctx.follow_on]])

    assert {:error, {:target_prerequisite_violation, details}} =
             target.id |> Targets.get_bands_for_target() |> TargetPrerequisites.validate_bands()

    assert [%{band_position: 2}] = details.offending_bands
  end

  test "paired adds, removals and generated rings validate their final state", ctx do
    target = target_fixture(ctx.owner, [[ctx.unrelated]])
    [band] = Targets.get_bands_for_target(target.id)

    assert {:error, {:target_prerequisite_violation, _}} =
             Targets.add_trait_group_to_band(band.id, ctx.follow_on.id)

    assert {:ok, [_, _]} =
             Targets.change_trait_groups_on_band(band.id, [ctx.follow_on.id, ctx.trigger.id], [])

    assert {:error, {:target_prerequisite_violation, _}} =
             Targets.remove_trait_group_from_band(band.id, ctx.trigger.id)

    assert {:error, {:target_prerequisite_violation, _}} =
             Targets.create_outer_band(target.id, ctx.trigger.id)

    assert Enum.map(Targets.get_bands_for_target(target.id), & &1.id) == [band.id]

    assert {:ok, _} = Targets.create_outer_band(target.id, [ctx.trigger.id, ctx.follow_on.id])

    assert {:ok, []} =
             Targets.change_trait_groups_on_band(band.id, [], [ctx.trigger.id, ctx.follow_on.id])
  end

  test "API previews and builds reject invalid rings without writing a partial target", ctx do
    ref = "prerequisite-api-#{System.unique_integer([:positive])}"

    params = %{
      "api_ref" => ref,
      "marketer_id" => ctx.owner.marketer_id,
      "title" => "Golf audience",
      "bullseye" => [ctx.follow_on.id, ctx.trigger.id, ctx.unrelated.id],
      "drop_order" => [ctx.trigger.id]
    }

    for opts <- [[dry_run: true], []] do
      assert {:error, {:target_prerequisite_violation, %{offending_bands: [%{band_position: 2}]}}} =
               AdminApi.Targets.build(nil, params, opts)

      refute Repo.get_by(Target, api_ref: ref)
    end

    good = Map.put(params, "drop_order", [[ctx.trigger.id, ctx.follow_on.id]])
    assert {:ok, %{result: "created", bands: [_, _]}} = AdminApi.Targets.build(nil, good, [])

    updated =
      Map.merge(good, %{
        "bullseye" => [ctx.unrelated.id],
        "drop_order" => [],
        "on_existing" => "update"
      })

    assert {:ok, %{result: "updated", bands: [_]}} = AdminApi.Targets.build(nil, updated, [])
  end

  test "shared group changes and copies are checked against all affected bands", ctx do
    target = target_fixture(ctx.owner, [[ctx.trigger, ctx.follow_on]])
    assert {:ok, _} = AdminApi.Targets.clone(nil, target, %{"api_ref" => "valid-golf-copy"})

    assert {:error, {:target_prerequisite_violation, details}} =
             TargetPrerequisites.validate_group_change(ctx.trigger.id, [
               ctx.golf.id,
               ctx.tennis.id
             ])

    assert length(details.offending_bands) == 2

    assert {:error, :trait_group_shared} =
             AudienceBuilder.set_topic(ctx.trigger, ctx.activities.id, [ctx.golf.id])

    invalid = target_fixture(ctx.owner, [[ctx.follow_on]])

    assert {:error, {:target_prerequisite_violation, _}} =
             AdminApi.Targets.clone(nil, invalid, %{"api_ref" => "invalid-golf-copy"})

    refute Repo.get_by(Target, api_ref: "invalid-golf-copy")
  end

  test "an invalid stored band cannot launch a campaign", ctx do
    Qlarius.AdCategoryFixtures.ensure_three_tap_type!()
    target = target_fixture(ctx.owner, [[ctx.follow_on]])
    %{campaign: campaign} = live_campaign_fixture(target, %{launched_at: nil})

    assert {:error, {:target_prerequisite_violation, _}} = Campaigns.launch_campaign(campaign)
    assert is_nil(Repo.reload!(campaign).launched_at)
  end

  test "catalog validation reports invalid bands and rejects retired, Skip, and Very Personal triggers",
       ctx do
    target = target_fixture(ctx.owner, [[ctx.follow_on]])
    [band] = Targets.get_bands_for_target(target.id)
    target_id = target.id
    band_id = band.id

    assert {:error,
            {:target_prerequisite_violation,
             %{offending_bands: [%{target_id: ^target_id, band_id: ^band_id}]}}} =
             TargetPrerequisites.validate_catalog_change(ctx.handicap.id)

    change!(ctx.golf, is_active: false)
    change!(ctx.mini_golf, is_skipped_tag: true)

    assert {:error, {:target_prerequisite_violation, %{catalog_issues: [%{issues: issues}]}}} =
             TargetPrerequisites.validate_catalog_change(ctx.activities.id)

    assert {:invalid_trigger, ctx.golf.id} in issues
    assert {:invalid_trigger, ctx.mini_golf.id} in issues
    identity = parent_trait_fixture("Gender Identity")
    identity_answer = trait_fixture(identity)
    link!(ctx.handicap, identity_answer)
    personal = parent_trait_fixture("Health history") |> change!(sensitivity_score: 2)
    personal_answer = trait_fixture(personal)
    link!(ctx.handicap, personal_answer)

    assert {:error, {:target_prerequisite_violation, %{catalog_issues: [%{issues: issues}]}}} =
             TargetPrerequisites.validate_catalog_change(ctx.handicap.id)

    assert {:very_personal_trigger, identity_answer.id} in issues
    assert {:very_personal_trigger, personal_answer.id} in issues
  end

  test "existing offers stop serving before sync runs, while alternative trigger answers still qualify",
       ctx do
    Qlarius.AdCategoryFixtures.ensure_three_tap_type!()
    target = target_fixture(ctx.owner, [[ctx.follow_on, ctx.trigger]])
    campaign = live_campaign_fixture(target)
    has_golf = me_file_fixture([ctx.golf, ctx.answer])
    alternative = me_file_fixture([ctx.mini_golf, ctx.answer])
    missing_trigger = me_file_fixture([ctx.answer])

    assert {:ok, _} = perform_job(PopulateTargetWorker, %{target_id: target.id})
    assert population_ids(target) == Enum.sort([has_golf.id, alternative.id])
    refute missing_trigger.id in population_ids(target)

    offer = offer_fixture(has_golf, campaign)
    other_offer = offer_fixture(alternative, campaign)

    completed_offer =
      offer_fixture(has_golf, live_campaign_fixture(target), %{is_current: false})
      |> Repo.reload!()

    completed_event =
      %AdEvent{
        offer_id: completed_offer.id,
        me_file_id: has_golf.id,
        campaign_id: completed_offer.campaign_id,
        media_run_id: completed_offer.media_run_id,
        media_piece_id: completed_offer.media_piece_id,
        is_offer_complete: true,
        is_payable: true,
        event_me_file_collect_amt: Decimal.new("0.10")
      }
      |> Repo.insert!()
      |> Repo.reload!()

    assert [{listed, 0}] = Offers.list_current_three_tap_offers(has_golf.id)
    assert listed.id == offer.id

    MeFiles.delete_mefile_tags(has_golf.id, ctx.activities.id, [ctx.golf.id])
    assert_enqueued worker: SyncMeFileToTargetPopulationsWorker, args: %{me_file_id: has_golf.id}
    assert has_golf.id in population_ids(target)
    assert Repo.get(Offer, offer.id)
    assert Offers.list_current_three_tap_offers(has_golf.id) == []
    assert is_nil(Offers.get_offer_with_media_piece(offer.id))
    refute Offers.still_available?(offer)
    assert {:error, :offer_no_longer_eligible} = ThreeTap.create_jump_ad_event(offer)
    refute Repo.exists?(from(event in AdEvent, where: event.offer_id == ^offer.id))
    assert Offers.still_available?(other_offer)

    assert :ok = perform_job(SyncMeFileToTargetPopulationsWorker, %{me_file_id: has_golf.id})
    assert population_ids(target) == [alternative.id]
    assert Repo.reload!(completed_offer) == completed_offer
    assert Repo.reload!(completed_event) == completed_event
  end

  defp population_ids(target) do
    from(population in TargetPopulation,
      join: band in assoc(population, :target_band),
      where: band.target_id == ^target.id,
      select: population.me_file_id,
      order_by: population.me_file_id
    )
    |> Repo.all()
  end

  defp set_opt_in!(trait, value), do: change!(trait, prerequisite_for_targeting: value)
  defp change!(trait, changes), do: trait |> Ecto.Changeset.change(changes) |> Repo.update!()

  defp link!(parent, trigger) do
    Repo.insert!(%TraitRelationship{
      kind: "prerequisite",
      trait_id: parent.id,
      related_trait_id: trigger.id
    })
  end
end
