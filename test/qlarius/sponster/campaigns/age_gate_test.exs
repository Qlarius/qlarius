defmodule Qlarius.Sponster.Campaigns.AgeGateTest do
  use Qlarius.DataCase, async: false

  alias Qlarius.AdCategoryFixtures
  alias Qlarius.Repo
  alias Qlarius.Sponster.Ads.AdCategory
  alias Qlarius.Sponster.Campaigns

  alias Qlarius.Sponster.Campaigns.{
    AgeGate,
    AudienceBuilder,
    Campaign,
    MediaRun,
    MediaSequence,
    Targets
  }

  alias Qlarius.Sponster.Marketing
  alias Qlarius.TargetingFixtures
  alias Qlarius.YouData.Traits.Trait

  setup do
    AdCategoryFixtures.ensure_three_tap_type!()
    ensure_age_parent!()

    marketer = TargetingFixtures.marketer_fixture()
    interest_parent = TargetingFixtures.parent_trait_fixture("Interest")
    coffee = TargetingFixtures.trait_fixture(interest_parent, "Coffee")

    age_traits =
      Map.new(16..30, fn age ->
        {age, ensure_age_child!(age)}
      end)

    cat_21 =
      AdCategoryFixtures.row_fixture(%{
        category_id: "SP08",
        ad_label: "Craft Beer #{System.unique_integer([:positive])}",
        age_gated: true,
        age_min: 21
      })

    cat_18 =
      AdCategoryFixtures.row_fixture(%{
        category_id: "SP09",
        ad_label: "Tattoo Studio #{System.unique_integer([:positive])}",
        age_gated: true,
        age_min: 18
      })

    cat_open =
      AdCategoryFixtures.row_fixture(%{
        category_id: "SP01",
        ad_label: "Bakery #{System.unique_integer([:positive])}",
        age_gated: false,
        age_min: nil
      })

    %{
      marketer: marketer,
      coffee: coffee,
      age_traits: age_traits,
      cat_21: cat_21,
      cat_18: cat_18,
      cat_open: cat_open
    }
  end

  defp ensure_age_parent! do
    case Repo.get(Trait, 93) do
      nil ->
        Repo.insert!(%Trait{
          id: 93,
          trait_name: "Age",
          display_order: 1,
          is_active: true,
          input_type: "single_select",
          added_by: 0,
          modified_by: 0
        })

      existing ->
        existing
    end
  end

  defp ensure_age_child!(age) do
    name = Integer.to_string(age)

    case Repo.get_by(Trait, parent_trait_id: 93, trait_name: name) do
      nil ->
        Repo.insert!(%Trait{
          trait_name: name,
          parent_trait_id: 93,
          display_order: age,
          is_active: true,
          input_type: "single_select",
          added_by: 0,
          modified_by: 0
        })

      existing ->
        existing
    end
  end

  defp sequence_for(marketer, category) do
    piece = AdCategoryFixtures.media_piece_fixture(category, marketer)

    seq =
      %MediaSequence{}
      |> MediaSequence.changeset(%{
        title: "Seq #{System.unique_integer([:positive])}",
        marketer_id: marketer.id
      })
      |> Repo.insert!()

    %MediaRun{}
    |> MediaRun.changeset(%{
      marketer_id: marketer.id,
      media_sequence_id: seq.id,
      media_piece_id: piece.id,
      frequency: 3,
      frequency_buffer_hours: 96,
      maximum_banner_count: 3,
      banner_retry_buffer_hours: 48
    })
    |> Repo.insert!()

    {seq, piece}
  end

  defp campaign_attrs(target, seq, title \\ "Age Gated Test") do
    %{
      "title" => title,
      "target_id" => target.id,
      "media_sequence_id" => seq.id
    }
  end

  describe "AgeGate.check_bands_for_category/2 and campaign save/launch" do
    test "blocks a 21+ category with an 18 to 24 age group", %{
      marketer: marketer,
      age_traits: ages,
      cat_21: cat_21
    } do
      group_18_24 =
        TargetingFixtures.trait_group_fixture(
          %{marketer_id: marketer.id},
          Enum.map(18..24, &ages[&1]),
          %{parent_trait_id: 93}
        )

      target = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[group_18_24]])
      {seq, _piece} = sequence_for(marketer, cat_21)

      assert {:error, {:age_gate_violation, details}} =
               Campaigns.create_campaign_with_ledger_and_bids(
                 marketer.id,
                 campaign_attrs(target, seq)
               )

      assert details.age_min == 21
      assert details.reason == :non_compliant_bands

      assert [%{band_label: "Bullseye", issue: :underage_traits, underage_ages: [18, 19, 20]}] =
               details.offending_bands

      msg = AgeGate.format_error(details)
      assert msg =~ cat_21.ad_label
      assert msg =~ "21+"
      assert msg =~ "18, 19, 20"
    end

    test "allows a 21+ category with a group starting at 21", %{
      marketer: marketer,
      coffee: coffee,
      age_traits: ages,
      cat_21: cat_21
    } do
      group_21_plus =
        TargetingFixtures.trait_group_fixture(
          %{marketer_id: marketer.id},
          Enum.map(21..30, &ages[&1]),
          %{parent_trait_id: 93}
        )

      coffee_group = TargetingFixtures.trait_group_fixture(%{marketer_id: marketer.id}, [coffee])

      # Bullseye has Age 21+ and Coffee; outer ring drops Coffee and keeps Age 21+.
      target =
        TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [
          [group_21_plus],
          [group_21_plus, coffee_group]
        ])

      {seq, _piece} = sequence_for(marketer, cat_21)

      assert {:ok, campaign} =
               Campaigns.create_campaign_with_ledger_and_bids(
                 marketer.id,
                 campaign_attrs(target, seq)
               )

      assert {:ok, launched} = Campaigns.launch_campaign(campaign)
      assert not is_nil(launched.launched_at)
    end

    test "blocks an 18+ category when ages 16 or 17 are included and allows 18+", %{
      marketer: marketer,
      age_traits: ages,
      cat_18: cat_18
    } do
      group_16_20 =
        TargetingFixtures.trait_group_fixture(
          %{marketer_id: marketer.id},
          Enum.map(16..20, &ages[&1]),
          %{parent_trait_id: 93}
        )

      target_bad = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[group_16_20]])
      {seq, _piece} = sequence_for(marketer, cat_18)

      assert {:error, {:age_gate_violation, details}} =
               Campaigns.create_campaign_with_ledger_and_bids(
                 marketer.id,
                 campaign_attrs(target_bad, seq)
               )

      assert details.age_min == 18
      assert [%{issue: :underage_traits, underage_ages: [16, 17]}] = details.offending_bands

      group_18_plus =
        TargetingFixtures.trait_group_fixture(
          %{marketer_id: marketer.id},
          Enum.map(18..25, &ages[&1]),
          %{parent_trait_id: 93}
        )

      target_ok = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[group_18_plus]])

      assert {:ok, _campaign} =
               Campaigns.create_campaign_with_ledger_and_bids(
                 marketer.id,
                 campaign_attrs(target_ok, seq)
               )
    end

    test "blocks exclusion-only targeting with no include age group", %{
      marketer: marketer,
      coffee: coffee,
      age_traits: ages,
      cat_21: cat_21
    } do
      coffee_group = TargetingFixtures.trait_group_fixture(%{marketer_id: marketer.id}, [coffee])

      anti_under_21 =
        TargetingFixtures.anti_trait_group_fixture(
          %{marketer_id: marketer.id},
          Enum.map(16..20, &ages[&1])
        )

      target =
        TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [
          [coffee_group, anti_under_21]
        ])

      {seq, _piece} = sequence_for(marketer, cat_21)

      assert {:error, {:age_gate_violation, details}} =
               Campaigns.create_campaign_with_ledger_and_bids(
                 marketer.id,
                 campaign_attrs(target, seq)
               )

      assert [%{band_label: "Bullseye", issue: :missing_age_group}] = details.offending_bands
    end

    test "blocks a multi-topic include group that mixes Age 21+ with non-Age traits", %{
      marketer: marketer,
      coffee: coffee,
      age_traits: ages,
      cat_21: cat_21
    } do
      mixed =
        TargetingFixtures.trait_group_fixture(
          %{marketer_id: marketer.id},
          [ages[21], coffee]
        )

      target = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[mixed]])
      {seq, _piece} = sequence_for(marketer, cat_21)

      assert {:error, {:age_gate_violation, details}} =
               Campaigns.create_campaign_with_ledger_and_bids(
                 marketer.id,
                 campaign_attrs(target, seq)
               )

      assert [%{issue: :missing_age_group}] = details.offending_bands
    end

    test "blocks when an outer band drops the age group", %{
      marketer: marketer,
      coffee: coffee,
      age_traits: ages,
      cat_21: cat_21
    } do
      group_21_plus =
        TargetingFixtures.trait_group_fixture(
          %{marketer_id: marketer.id},
          Enum.map(21..30, &ages[&1]),
          %{parent_trait_id: 93}
        )

      coffee_group = TargetingFixtures.trait_group_fixture(%{marketer_id: marketer.id}, [coffee])

      # Bullseye has Age 21+ and Coffee; Ring 1 drops Age 21+!
      target =
        TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [
          [coffee_group],
          [group_21_plus, coffee_group]
        ])

      {seq, _piece} = sequence_for(marketer, cat_21)

      assert {:error, {:age_gate_violation, details}} =
               Campaigns.create_campaign_with_ledger_and_bids(
                 marketer.id,
                 campaign_attrs(target, seq)
               )

      assert [%{band_label: "Ring 1", issue: :missing_age_group}] = details.offending_bands
    end

    test "fails closed when a category is age_gated but age_min is missing", %{
      marketer: marketer,
      age_traits: ages
    } do
      group_21_plus =
        TargetingFixtures.trait_group_fixture(
          %{marketer_id: marketer.id},
          Enum.map(21..30, &ages[&1]),
          %{parent_trait_id: 93}
        )

      target = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[group_21_plus]])
      bands = Targets.get_bands_for_target(target.id)

      broken_category = %AdCategory{
        row_id: "SP08-99",
        ad_label: "Broken Gated Category",
        age_gated: true,
        age_min: nil
      }

      assert {:error, {:age_gate_violation, details}} =
               AgeGate.check_bands_for_category(bands, broken_category)

      assert details.reason == :missing_age_min
      assert AgeGate.format_error(details) =~ "no minimum age configured"
    end
  end

  describe "blocking post-save edits into violation" do
    test "blocks dropping the age group, editing trait group to underage, or changing media piece to 21+",
         %{
           marketer: marketer,
           coffee: coffee,
           age_traits: ages,
           cat_21: cat_21,
           cat_open: cat_open
         } do
      group_21_plus =
        TargetingFixtures.trait_group_fixture(
          %{marketer_id: marketer.id},
          Enum.map(21..25, &ages[&1]),
          %{parent_trait_id: 93}
        )

      coffee_group = TargetingFixtures.trait_group_fixture(%{marketer_id: marketer.id}, [coffee])

      target =
        TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [
          [group_21_plus, coffee_group]
        ])

      {seq, _piece} = sequence_for(marketer, cat_21)

      {:ok, campaign} =
        Campaigns.create_campaign_with_ledger_and_bids(marketer.id, campaign_attrs(target, seq))

      # 1. Creating an outer band that drops the age group is blocked.
      assert {:error, {:age_gate_violation, _}} =
               Targets.create_outer_band(target.id, group_21_plus.id)

      # 2. Removing the age group from the bullseye band is blocked.
      [bullseye] = Targets.get_bands_for_target(target.id)

      assert {:error, {:age_gate_violation, _}} =
               Targets.remove_trait_group_from_band(bullseye.id, group_21_plus.id)

      # 3. Editing the trait group to include underage age 18 is blocked.
      assert {:error, {:age_gate_violation, _}} =
               AudienceBuilder.set_topic(group_21_plus, 93, [ages[18].id, ages[21].id])

      # 4. Launch still works while compliant.
      {:ok, launched} = Campaigns.launch_campaign(campaign)

      # 5. Changing an ungated launched campaign's media piece category to 21+ is blocked when target has no age group.
      ungated_target =
        TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[coffee_group]])

      {open_seq, open_piece} = sequence_for(marketer, cat_open)

      {:ok, open_campaign} =
        Campaigns.create_campaign_with_ledger_and_bids(
          marketer.id,
          campaign_attrs(ungated_target, open_seq, "Open -> Gated")
        )

      {:ok, _launched_open} = Campaigns.launch_campaign(open_campaign)

      assert {:error, {:age_gate_violation, details}} =
               Marketing.update_media_piece(open_piece, %{"ad_category_id" => cat_21.id})

      assert details.age_min == 21
      assert not is_nil(launched.launched_at)
    end

    test "blocks refresh_campaign_offers and reactivate_campaign when an existing campaign is out of compliance",
         %{
           marketer: marketer,
           coffee: coffee,
           cat_21: cat_21
         } do
      coffee_group = TargetingFixtures.trait_group_fixture(%{marketer_id: marketer.id}, [coffee])
      target = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[coffee_group]])
      {seq, _piece} = sequence_for(marketer, cat_21)

      # Simulate a pre-existing legacy launched campaign already in the DB.
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      legacy =
        %Campaign{}
        |> Campaign.changeset(%{
          title: "Legacy Violating Campaign",
          marketer_id: marketer.id,
          target_id: target.id,
          media_sequence_id: seq.id,
          start_date: now
        })
        |> Ecto.Changeset.put_change(:launched_at, now)
        |> Repo.insert!()

      assert {:error, {:age_gate_violation, _}} = Campaigns.refresh_campaign_offers(legacy)

      assert {:error, {:age_gate_violation, _}} =
               Campaigns.update_campaign_details(legacy, %{"title" => "Renamed"})

      {:ok, deactivated} = Campaigns.deactivate_campaign(legacy)
      assert {:error, {:age_gate_violation, _}} = Campaigns.reactivate_campaign(deactivated)
    end
  end

  describe "read-only audit helpers" do
    test "audit_launched_campaigns and audit_legacy_ad_categories report risks without mutating data",
         %{
           marketer: marketer,
           coffee: coffee,
           cat_21: cat_21
         } do
      coffee_group = TargetingFixtures.trait_group_fixture(%{marketer_id: marketer.id}, [coffee])
      target = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[coffee_group]])
      {seq, _piece} = sequence_for(marketer, cat_21)
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      violating =
        %Campaign{}
        |> Campaign.changeset(%{
          title: "Audit Violating",
          marketer_id: marketer.id,
          target_id: target.id,
          media_sequence_id: seq.id,
          start_date: now
        })
        |> Ecto.Changeset.put_change(:launched_at, now)
        |> Repo.insert!()

      violations = AgeGate.audit_launched_campaigns()
      assert Enum.any?(violations, &(&1.campaign.id == violating.id))

      legacy_alcohol =
        AdCategoryFixtures.row_fixture(%{
          row_id: "LEGACY-#{System.unique_integer([:positive])}",
          category_id: "LEGACY",
          category_name: "Legacy",
          ad_label: "Craft Beer & Wine #{System.unique_integer([:positive])}",
          cohort: "legacy",
          age_gated: false,
          age_min: nil
        })

      legacy_risks = AgeGate.audit_legacy_ad_categories()
      assert Enum.any?(legacy_risks, &(&1.category.id == legacy_alcohol.id))
    end
  end
end
