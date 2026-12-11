defmodule QlariusWeb.Api.Admin.AgeGateApiTest do
  use QlariusWeb.ConnCase, async: false

  alias Qlarius.Accounts.{AdminApiTokens, User}
  alias Qlarius.AdCategoryFixtures
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.{Campaign, MediaRun, MediaSequence}
  alias Qlarius.TargetingFixtures
  alias Qlarius.YouData.Traits.Trait

  @png <<137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8,
         2, 0, 0, 0, 144, 119, 83, 222, 0, 0, 0, 12, 73, 68, 65, 84, 8, 215, 99, 248, 255, 255,
         63, 0, 5, 254, 2, 254, 167, 53, 129, 132, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130>>

  setup do
    admin =
      %User{}
      |> User.registration_changeset(%{
        "alias" => "age-api-admin-#{System.unique_integer([:positive])}"
      })
      |> Ecto.Changeset.put_change(:role, "admin")
      |> Repo.insert!()

    {:ok, _token, raw} = AdminApiTokens.issue(admin, "age-gate-test")
    AdCategoryFixtures.ensure_three_tap_type!()
    ensure_age_parent!()

    ages = Map.new(18..30, fn age -> {age, ensure_age_child!(age)} end)
    interest_parent = TargetingFixtures.parent_trait_fixture("Drinks")
    craft = TargetingFixtures.trait_fixture(interest_parent, "Craft")

    cat_21 =
      AdCategoryFixtures.row_fixture(%{
        category_id: "SP08",
        ad_label: "Spirits #{System.unique_integer([:positive])}",
        age_gated: true,
        age_min: 21
      })

    cat_open =
      AdCategoryFixtures.row_fixture(%{
        category_id: "SP01",
        ad_label: "Soda #{System.unique_integer([:positive])}",
        age_gated: false,
        age_min: nil
      })

    %{
      token: raw,
      ages: ages,
      interest_parent: interest_parent,
      craft: craft,
      cat_21: cat_21,
      cat_open: cat_open,
      n: System.unique_integer([:positive])
    }
  end

  defp authed(token), do: build_conn() |> put_req_header("authorization", "Bearer #{token}")

  defp banner(filename \\ "banner.png") do
    path = Path.join(System.tmp_dir!(), "age-banner-#{System.unique_integer([:positive])}.png")
    File.write!(path, @png)
    %Plug.Upload{path: path, filename: filename, content_type: "image/png"}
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

  test "POST /api/admin/ptp_campaigns/builds returns 422 age_gate_violation on underage group or outer band dropping age",
       %{token: token, ages: ages, interest_parent: interest_parent, craft: craft, cat_21: cat_21, n: n} do
    # 1. Underage group (18-24) on 21+ category fails on dry_run and real build.
    payload_underage = %{
      "api_ref_base" => "ptp-2612-spirits#{n}-nat",
      "dry_run" => true,
      "marketer" => %{"business_name" => "Spirits #{n}"},
      "media_piece" => %{
        "title" => "Spirits Ad",
        "body_copy" => "Enjoy responsibly.",
        "media_piece_type_id" => 1,
        "ad_category_row_id" => cat_21.row_id,
        "display_url" => "spirits.example",
        "jump_url" => "https://spirits.example"
      },
      "trait_groups" => [
        %{
          "title" => "Ages 18-24",
          "parent_trait_id" => 93,
          "trait_ids" => Enum.map(18..24, &ages[&1].id)
        }
      ],
      "target" => %{"title" => "Underage Target", "drop_order" => []},
      "sequence" => %{"title" => "Spirits Seq"},
      "campaign" => %{"title" => "Spirits PTP"}
    }

    resp =
      authed(token)
      |> post(~p"/api/admin/ptp_campaigns/builds", %{
        "payload" => Jason.encode!(payload_underage),
        "banner_image" => banner()
      })
      |> json_response(422)

    assert resp["error"] == "age_gate_violation"
    assert resp["age_min"] == 21
    assert resp["ad_category_row_id"] == cat_21.row_id
    assert [%{"band_label" => "Bullseye", "issue" => "underage_traits", "underage_ages" => [18, 19, 20]}] =
             resp["offending_bands"]

    # 2. Outer band drops the 21+ age group (drop_order: [0] drops index 0 = Ages 21-30).
    payload_outer_drop =
      payload_underage
      |> Map.put("api_ref_base", "ptp-2612-spiritsdrop#{n}-nat")
      |> Map.put("dry_run", false)
      |> Map.put("trait_groups", [
        %{
          "title" => "Ages 21-30",
          "parent_trait_id" => 93,
          "trait_ids" => Enum.map(21..30, &ages[&1].id)
        },
        %{
          "title" => "Craft",
          "parent_trait_id" => interest_parent.id,
          "trait_ids" => [craft.id]
        }
      ])
      |> Map.put("target", %{"title" => "Drops Age", "drop_order" => [0]})

    drop_resp =
      authed(token)
      |> post(~p"/api/admin/ptp_campaigns/builds", %{
        "payload" => Jason.encode!(payload_outer_drop),
        "banner_image" => banner()
      })
      |> json_response(422)

    assert drop_resp["error"] == "age_gate_violation"
    assert [%{"band_label" => "Ring 1", "issue" => "missing_age_group"}] = drop_resp["offending_bands"]
    # Transaction rolled back: campaign was not created.
    assert is_nil(Repo.get_by(Campaign, api_ref: "ptp-2612-spiritsdrop#{n}-nat.campaign"))

    # 3. Dropping Craft (index 1) while keeping Ages 21-30 on every band succeeds.
    payload_ok =
      payload_outer_drop
      |> Map.put("api_ref_base", "ptp-2612-spiritsok#{n}-nat")
      |> Map.put("target", %{"title" => "Keeps Age", "drop_order" => [1]})

    ok_resp =
      authed(token)
      |> post(~p"/api/admin/ptp_campaigns/builds", %{
        "payload" => Jason.encode!(payload_ok),
        "banner_image" => banner()
      })
      |> json_response(201)

    assert ok_resp["result"] == "created"
    assert is_integer(ok_resp["campaign_id"])
  end

  test "POST /api/admin/campaigns (dry_run & create), launch preflight, trait_group edits, and media_piece patch enforce age gate",
       %{token: token, ages: ages, craft: craft, cat_21: cat_21, cat_open: cat_open, n: n} do
    marketer = TargetingFixtures.marketer_fixture()

    group_21 =
      TargetingFixtures.trait_group_fixture(
        %{marketer_id: marketer.id},
        Enum.map(21..25, &ages[&1]),
        %{parent_trait_id: 93}
      )

    craft_group = TargetingFixtures.trait_group_fixture(%{marketer_id: marketer.id}, [craft])

    bad_target = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[craft_group]])
    good_target = TargetingFixtures.target_fixture(%{marketer_id: marketer.id}, [[group_21]])

    piece_21 = AdCategoryFixtures.media_piece_fixture(cat_21, marketer)
    piece_open = AdCategoryFixtures.media_piece_fixture(cat_open, marketer)

    seq_21 =
      %MediaSequence{}
      |> MediaSequence.changeset(%{title: "Seq 21", marketer_id: marketer.id})
      |> Repo.insert!()

    %MediaRun{}
    |> MediaRun.changeset(%{
      marketer_id: marketer.id,
      media_sequence_id: seq_21.id,
      media_piece_id: piece_21.id,
      frequency: 3,
      frequency_buffer_hours: 96,
      maximum_banner_count: 3,
      banner_retry_buffer_hours: 48
    })
    |> Repo.insert!()

    seq_open =
      %MediaSequence{}
      |> MediaSequence.changeset(%{title: "Seq Open", marketer_id: marketer.id})
      |> Repo.insert!()

    %MediaRun{}
    |> MediaRun.changeset(%{
      marketer_id: marketer.id,
      media_sequence_id: seq_open.id,
      media_piece_id: piece_open.id,
      frequency: 3,
      frequency_buffer_hours: 96,
      maximum_banner_count: 3,
      banner_retry_buffer_hours: 48
    })
    |> Repo.insert!()

    # 1. POST /api/admin/campaigns dry_run blocked on bad_target + seq_21.
    dry_resp =
      authed(token)
      |> post(~p"/api/admin/campaigns", %{
        api_ref: "ptp-2612-bad#{n}-nat.campaign",
        marketer_id: marketer.id,
        target_id: bad_target.id,
        media_sequence_id: seq_21.id,
        title: "Bad 21+ Campaign",
        dry_run: true
      })
      |> json_response(422)

    assert dry_resp["error"] == "age_gate_violation"
    assert dry_resp["age_min"] == 21

    # 2. POST /api/admin/campaigns succeeds on good_target + seq_21.
    created =
      authed(token)
      |> post(~p"/api/admin/campaigns", %{
        api_ref: "ptp-2612-good#{n}-nat.campaign",
        marketer_id: marketer.id,
        target_id: good_target.id,
        media_sequence_id: seq_21.id,
        title: "Good 21+ Campaign"
      })
      |> json_response(201)

    assert created["result"] == "created"

    # 3. Adding underage trait 18 to group_21 via POST /api/admin/trait_groups/:id/traits is blocked.
    tg_resp =
      authed(token)
      |> post(~p"/api/admin/trait_groups/#{group_21.id}/traits", %{
        add: [ages[18].id]
      })
      |> json_response(422)

    assert tg_resp["error"] == "age_gate_violation"

    # 4. Creating an open campaign on bad_target then patching piece_open to 21+ is blocked.
    open_created =
      authed(token)
      |> post(~p"/api/admin/campaigns", %{
        api_ref: "ptp-2612-open#{n}-nat.campaign",
        marketer_id: marketer.id,
        target_id: bad_target.id,
        media_sequence_id: seq_open.id,
        title: "Open Campaign"
      })
      |> json_response(201)

    assert open_created["result"] == "created"

    patch_resp =
      authed(token)
      |> patch(~p"/api/admin/media_pieces/#{piece_open.id}", %{
        ad_category_row_id: cat_21.row_id
      })
      |> json_response(422)

    assert patch_resp["error"] == "age_gate_violation"

    # 5. Launch preflight blocks an already-existing non-compliant draft campaign.
    legacy_draft =
      %Campaign{}
      |> Campaign.changeset(%{
        title: "Legacy Draft",
        marketer_id: marketer.id,
        target_id: bad_target.id,
        media_sequence_id: seq_21.id,
        start_date: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      })
      |> Repo.insert!()

    Qlarius.Sponster.Campaigns.create_missing_bids(
      Repo.preload(legacy_draft, [:bids, target: :target_bands, media_sequence: :media_runs])
    )

    launch_resp =
      authed(token)
      |> post(~p"/api/admin/campaigns/#{legacy_draft.id}/launch", %{confirm: true})
      |> json_response(422)

    assert launch_resp["error"] == "age_gate_violation"
  end
end
