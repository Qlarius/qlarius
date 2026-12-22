defmodule Qlarius.YouData.TagRecommendations.OpportunityTest do
  use Qlarius.DataCase, async: false
  use Oban.Testing, repo: Qlarius.Repo

  import Ecto.Query
  import ExUnit.CaptureLog
  import Qlarius.TargetingFixtures

  alias Qlarius.Jobs.{RefreshTargetingSnapshotWorker, SyncMeFileToTargetPopulationsWorker}
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Sponster.Campaigns.{TargetBand, TargetPopulation}
  alias Qlarius.System, as: Settings
  alias Qlarius.Tiqit.ContentAudienceTarget
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.TagRecommendations.{Opportunity, TargetingSnapshot}
  alias Qlarius.YouData.Traits.Trait

  setup do
    TargetingSnapshot.clear()
    on_exit(&TargetingSnapshot.clear/0)

    [car, pet, food] = for name <- ~w(Car Pet Food), do: parent_trait_fixture(name)

    %{
      owner: %{marketer_id: marketer_fixture().id},
      car: car,
      pet: pet,
      food: food,
      sedan: trait_fixture(car, "Sedan"),
      truck: trait_fixture(car, "Truck"),
      dog: trait_fixture(pet, "Dog"),
      cat: trait_fixture(pet, "Cat"),
      vegan: trait_fixture(food, "Vegan"),
      me_file: me_file_fixture() |> unlimited!()
    }
  end

  defp unlimited!(me_file) do
    me_file |> Ecto.Changeset.change(throttle_ad_count: 50, throttle_days: 0) |> Repo.update!()
  end

  defp group(ctx, traits), do: trait_group_fixture(ctx.owner, traits)
  defp anti(ctx, traits), do: anti_trait_group_fixture(ctx.owner, traits)

  # Outermost band first, as `target_fixture/2` takes them.
  defp campaign!(ctx, bands, attrs \\ %{}),
    do: ctx.owner |> target_fixture(bands) |> live_campaign_fixture(attrs)

  defp score(ctx, parents \\ nil) do
    TargetingSnapshot.clear()
    :ok = TargetingSnapshot.install(TargetingSnapshot.build())
    parents = parents || [ctx.car, ctx.pet, ctx.food]
    {:ok, scores} = Opportunity.compute(ctx.me_file.id, Enum.map(parents, & &1.id))
    scores
  end

  defp near(scores, trait), do: get_in(scores, [trait.id, :near_match]) || 0.0

  describe "near matches" do
    test "one missing answer beats two", ctx do
      campaign!(ctx, [[group(ctx, [ctx.sedan])]])
      campaign!(ctx, [[group(ctx, [ctx.dog]), group(ctx, [ctx.vegan])]])

      scores = score(ctx)
      assert near(scores, ctx.car) == 1.0
      assert near(scores, ctx.pet) > 0
      assert near(scores, ctx.pet) == near(scores, ctx.food)
      assert near(scores, ctx.pet) < near(scores, ctx.car)
    end

    test "three missing answers are too far away", ctx do
      campaign!(ctx, [
        [group(ctx, [ctx.sedan]), group(ctx, [ctx.dog]), group(ctx, [ctx.vegan])]
      ])

      assert score(ctx) == %{}
    end

    test "a path that needs an existing answer changed is not one", ctx do
      tag_me_file!(ctx.me_file, [ctx.truck])
      campaign!(ctx, [[group(ctx, [ctx.sedan]), group(ctx, [ctx.dog])]])

      # Car is answered, so it is not a candidate.
      assert score(ctx, [ctx.pet, ctx.food]) == %{}
    end

    test "a held or required anti-group trait rules the band out", ctx do
      tag_me_file!(ctx.me_file, [ctx.vegan])
      campaign!(ctx, [[group(ctx, [ctx.dog]), anti(ctx, [ctx.vegan])]])
      campaign!(ctx, [[group(ctx, [ctx.sedan]), anti(ctx, [ctx.sedan])]])

      assert score(ctx, [ctx.car, ctx.pet]) == %{}
    end

    test "a single-select parent cannot give two answers at once", ctx do
      campaign!(ctx, [[group(ctx, [ctx.dog]), group(ctx, [ctx.cat])]])
      assert near(score(ctx), ctx.pet) == 1.0

      ctx.pet |> Ecto.Changeset.change(input_type: "single_select") |> Repo.update!()
      assert score(ctx) == %{}
    end

    test "a tighter band with the same run adds nothing", ctx do
      tag_me_file!(ctx.me_file, [ctx.sedan])
      car = group(ctx, [ctx.sedan])
      campaign!(ctx, [[car], [car, group(ctx, [ctx.dog])]])

      assert score(ctx, [ctx.pet]) == %{}
    end

    test "offered, finished and ended runs do not count", ctx do
      offered = campaign!(ctx, [[group(ctx, [ctx.sedan])]])
      offer_fixture(ctx.me_file, offered)

      finished = campaign!(ctx, [[group(ctx, [ctx.dog])]])

      Repo.insert!(%AdEvent{
        me_file_id: ctx.me_file.id,
        campaign_id: finished.campaign.id,
        media_run_id: finished.run.id,
        media_piece_id: finished.piece.id,
        is_offer_complete: true
      })

      campaign!(ctx, [[group(ctx, [ctx.vegan])]], %{
        end_date: NaiveDateTime.add(NaiveDateTime.utc_now(:second), -1, :hour)
      })

      assert score(ctx) == %{}
    end

    test "throttled runs count only as far as activation leaves room", ctx do
      campaign!(ctx, [[group(ctx, [ctx.dog])]], %{is_throttled: true})
      assert near(score(ctx), ctx.pet) == 1.0

      ctx.me_file |> Ecto.Changeset.change(throttle_ad_count: 0) |> Repo.update!()
      assert score(ctx) == %{}
    end

    test "creator boosts score on their own, and gates never do", ctx do
      creator = %{creator_id: creator_fixture().id}
      boosted = target_fixture(creator, [[trait_group_fixture(creator, [ctx.dog])]])
      gated = target_fixture(creator, [[trait_group_fixture(creator, [ctx.vegan])]])

      for {target, mode} <- [{boosted, :boost}, {gated, :gate}] do
        Repo.insert!(%ContentAudienceTarget{
          target_id: target.id,
          mode: mode,
          creator_id: creator.creator_id
        })
      end

      assert score(ctx) == %{ctx.pet.id => %{near_match: 0.0, creator: 1.0}}
    end
  end

  test "agrees with population sync about which answers reach a new band", ctx do
    car = group(ctx, [ctx.sedan, ctx.truck])
    tag_me_file!(ctx.me_file, [ctx.sedan])

    campaign!(ctx, [[car, anti(ctx, [ctx.cat])], [car, group(ctx, [ctx.dog])]])
    campaign!(ctx, [[group(ctx, [ctx.dog, ctx.cat]), anti(ctx, [ctx.truck])]])
    campaign!(ctx, [[group(ctx, [ctx.vegan]), anti(ctx, [ctx.sedan])]])

    before = synced_targets(ctx.me_file)
    scores = score(ctx, [ctx.pet, ctx.food])

    for {parent, options} <- [{ctx.pet, [ctx.dog, ctx.cat]}, {ctx.food, [ctx.vegan]}] do
      gains? =
        Enum.any?(options, fn option ->
          tag_me_file!(ctx.me_file, [option])
          gained = synced_targets(ctx.me_file) -- before

          Repo.delete_all(
            from t in MeFileTag,
              where: t.me_file_id == ^ctx.me_file.id and t.trait_id == ^option.id
          )

          gained != []
        end)

      assert gains? == near(scores, parent) > 0
    end
  end

  defp synced_targets(me_file) do
    perform_job(SyncMeFileToTargetPopulationsWorker, %{"me_file_id" => me_file.id})

    Repo.all(
      from p in TargetPopulation,
        join: b in TargetBand,
        on: b.id == p.target_band_id,
        where: p.me_file_id == ^me_file.id,
        select: b.target_id
    )
  end

  describe "snapshot" do
    test "keeps the newest version whatever order they arrive in" do
      old = %{version: 10, targets: [], traits: %{}}
      assert :ok = TargetingSnapshot.install(%{old | version: 20})
      assert :stale = TargetingSnapshot.install(old)
      assert TargetingSnapshot.version() == 20
    end

    test "a cold node falls back and asks for one refresh", ctx do
      Settings.set_global_variable("MEFILE_SCORING_MODE", "on")

      assert Opportunity.load(ctx.me_file.id, [ctx.pet.id], & &1) == %{}
      assert Opportunity.load(ctx.me_file.id, [ctx.pet.id], & &1) == %{}
      assert [_one] = all_enqueued(worker: RefreshTargetingSnapshotWorker)
    end

    test "the job publishes, and does nothing while scoring is off", ctx do
      campaign!(ctx, [[group(ctx, [ctx.dog])]])
      :ok = perform_job(RefreshTargetingSnapshotWorker, %{})
      :sys.get_state(TargetingSnapshot)
      assert TargetingSnapshot.version() == nil

      Settings.set_global_variable("MEFILE_SCORING_MODE", "on")
      :ok = perform_job(RefreshTargetingSnapshotWorker, %{})
      :sys.get_state(TargetingSnapshot)

      assert %{near_match: 1.0} =
               Opportunity.load(ctx.me_file.id, [ctx.pet.id], & &1)[ctx.pet.id]
    end

    test "holds no MeFile data", ctx do
      tag_me_file!(ctx.me_file, [ctx.dog])
      campaign!(ctx, [[group(ctx, [ctx.dog])]])
      snapshot = TargetingSnapshot.build()

      assert snapshot |> Map.keys() |> Enum.sort() == [:targets, :traits, :version]
      assert Map.keys(snapshot.traits) == [ctx.dog.id]
    end
  end

  test "shadow mode returns nothing and logs no tag, answer or MeFile", ctx do
    Settings.set_global_variable("MEFILE_SCORING_MODE", "shadow")
    campaign!(ctx, [[group(ctx, [ctx.dog])]])
    :ok = TargetingSnapshot.install(TargetingSnapshot.build())
    ids = [ctx.car.id, ctx.pet.id]

    log =
      capture_log([level: :info], fn ->
        rank = fn scores -> Enum.sort_by(ids, &(-(get_in(scores, [&1, :near_match]) || 0))) end
        assert Opportunity.load(ctx.me_file.id, ids, rank) == %{}
        for pid <- Task.Supervisor.children(Qlarius.TaskSupervisor), do: await_exit(pid)
      end)

    if Logger.level() in [:debug, :info] do
      assert log =~ "result=scored"
      assert log =~ "first_changed=true"
    end

    refute log =~ "Pet"
    refute log =~ to_string(ctx.me_file.id) <> " "
  end

  defp await_exit(pid) do
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, _, _, _}, 2_000
  end

  test "fixtures mark their options as real answers", ctx do
    assert %Trait{is_active: true, is_skipped_tag: false} = Repo.reload!(ctx.dog)
  end
end
