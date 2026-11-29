defmodule QlariusWeb.Api.Admin.CosmeticRenameTest do
  use QlariusWeb.ConnCase, async: false

  import Ecto.Query
  import Qlarius.TargetingFixtures

  alias Qlarius.Accounts.{AdminApiTokens, User}
  alias Qlarius.Repo

  alias Qlarius.Sponster.Campaigns.{
    Campaign,
    MediaSequence,
    Target,
    TraitGroup
  }

  alias Qlarius.YouData.Traits.TraitAuditEntry

  setup do
    admin =
      %User{}
      |> User.registration_changeset(%{
        "alias" => "rename-admin-#{System.unique_integer([:positive])}"
      })
      |> Ecto.Changeset.put_change(:role, "admin")
      |> Repo.insert!()

    {:ok, _token, raw} = AdminApiTokens.issue(admin, "rename-test")

    food = parent_trait_fixture("Food #{System.unique_integer([:positive])}")
    burgers = trait_fixture(food, "Hamburgers")
    marketer = marketer_fixture()
    n = System.unique_integer([:positive])

    conn = build_conn() |> put_req_header("authorization", "Bearer #{raw}")

    group =
      conn
      |> post(~p"/api/admin/trait_groups", %{
        api_ref: "ptp-2611-rename-phx.tg-#{n}",
        title: "Burger fans",
        description: "Original",
        marketer_id: marketer.id,
        parent_trait_id: food.id,
        trait_ids: [burgers.id]
      })
      |> json_response(201)
      |> Map.fetch!("trait_group")

    %{conn: conn, marketer: marketer, group: group, burgers: burgers, n: n}
  end

  test "renaming a trait group trims the title and leaves membership alone", %{
    conn: conn,
    group: group,
    burgers: burgers
  } do
    body =
      conn
      |> patch(~p"/api/admin/trait_groups/#{group["id"]}", %{
        title: "  Burger fans in Phoenix  ",
        description: " OR of those answers "
      })
      |> json_response(200)

    assert body["result"] == "updated"
    assert body["trait_group"]["title"] == "Burger fans in Phoenix"
    assert body["trait_group"]["description"] == "OR of those answers"
    assert body["trait_group"]["trait_ids"] == [burgers.id]
    assert body["trait_group"]["role"] == "include"
    assert body["trait_group"]["api_ref"] == group["api_ref"]
    assert body["differences"]["title"]["current"] == "Burger fans"
    assert body["differences"]["title"]["requested"] == "Burger fans in Phoenix"

    stored = Repo.get!(TraitGroup, group["id"])
    assert stored.title == "Burger fans in Phoenix"

    audit = audit_row("trait_group_renamed", group["id"])
    assert audit.token_label == "rename-test"
    assert audit.before["title"] == "Burger fans"
    assert audit.after["title"] == "Burger fans in Phoenix"
  end

  test "a trait group dry run writes nothing", %{conn: conn, group: group} do
    body =
      conn
      |> patch(~p"/api/admin/trait_groups/#{group["id"]}", %{
        title: "Preview",
        dry_run: true
      })
      |> json_response(200)

    assert body["result"] == "would_update"
    assert body["trait_group"]["title"] == "Burger fans"
    assert body["differences"]["title"]["requested"] == "Preview"
    assert Repo.get!(TraitGroup, group["id"]).title == "Burger fans"
    refute audit_row("trait_group_renamed", group["id"])
  end

  test "a trait group patch rejects structural fields", %{conn: conn, group: group} do
    body =
      conn
      |> patch(~p"/api/admin/trait_groups/#{group["id"]}", %{
        title: "Still burgers",
        role: "anti",
        trait_ids: [],
        parent_trait_id: 1,
        marketer_id: 1,
        api_ref: "ptp-2611-rename-phx.other"
      })
      |> json_response(422)

    assert body["error"] == "unexpected_fields"

    for field <- ~w(role trait_ids parent_trait_id marketer_id api_ref) do
      assert body["message"] =~ field
    end

    assert Repo.get!(TraitGroup, group["id"]).title == "Burger fans"
  end

  test "a missing trait group is 404", %{conn: conn} do
    body = conn |> patch(~p"/api/admin/trait_groups/0", %{title: "Nope"}) |> json_response(404)
    assert body["error"] == "not_found"
  end

  test "a blank or oversized title is rejected", %{conn: conn, group: group} do
    blank =
      conn
      |> patch(~p"/api/admin/trait_groups/#{group["id"]}", %{title: "   "})
      |> json_response(422)

    assert blank["error"] == "title_required"

    long =
      conn
      |> patch(~p"/api/admin/trait_groups/#{group["id"]}", %{
        title: String.duplicate("a", 256)
      })
      |> json_response(422)

    assert long["error"] == "title_too_long"
    assert Repo.get!(TraitGroup, group["id"]).title == "Burger fans"
  end

  test "renaming a frozen target leaves its bands untouched", %{
    conn: conn,
    marketer: marketer,
    group: group,
    n: n
  } do
    created =
      conn
      |> post(~p"/api/admin/targets/builds", %{
        api_ref: "ptp-2611-rename-phx.target-#{n}",
        marketer_id: marketer.id,
        title: "Phoenix",
        description: "Original target",
        bullseye: [group["id"]]
      })
      |> json_response(201)

    target_id = created["target"]["id"]
    freeze!(marketer, target_id)

    before = conn |> get(~p"/api/admin/targets/#{target_id}") |> json_response(200)
    assert before["target"]["frozen"] == true
    bands = before["target"]["bands"]
    assert bands != []

    dry =
      conn
      |> patch(~p"/api/admin/targets/#{target_id}", %{title: "Preview", dry_run: true})
      |> json_response(200)

    assert dry["result"] == "would_update"
    assert dry["target"]["title"] == "Phoenix"
    assert dry["target"]["bands"] == bands
    assert Repo.get!(Target, target_id).title == "Phoenix"
    refute audit_row("target_renamed", target_id)

    body =
      conn
      |> patch(~p"/api/admin/targets/#{target_id}", %{
        title: "  Phoenix taco fans  ",
        description: " Bullseye copy "
      })
      |> json_response(200)

    assert body["result"] == "updated"
    assert body["target"]["title"] == "Phoenix taco fans"
    assert body["target"]["description"] == "Bullseye copy"
    assert body["target"]["frozen"] == true
    assert body["target"]["bands"] == bands
    assert body["target"]["population_status"] == before["target"]["population_status"]
    assert Repo.get!(Target, target_id).title == "Phoenix taco fans"

    audit = audit_row("target_renamed", target_id)
    assert audit.token_label == "rename-test"
    assert audit.after["title"] == "Phoenix taco fans"
  end

  test "a target patch rejects structural fields and a missing id is 404", %{
    conn: conn,
    marketer: marketer,
    group: group,
    n: n
  } do
    created =
      conn
      |> post(~p"/api/admin/targets/builds", %{
        api_ref: "ptp-2611-rename-phx.target-b-#{n}",
        marketer_id: marketer.id,
        title: "Phoenix",
        bullseye: [group["id"]]
      })
      |> json_response(201)

    target_id = created["target"]["id"]

    body =
      conn
      |> patch(~p"/api/admin/targets/#{target_id}", %{
        title: "Nope",
        api_ref: "ptp-2611-rename-phx.other",
        marketer_id: marketer.id
      })
      |> json_response(422)

    assert body["error"] == "unexpected_fields"
    assert body["message"] =~ "api_ref"
    assert body["message"] =~ "marketer_id"
    assert Repo.get!(Target, target_id).title == "Phoenix"

    missing = conn |> patch(~p"/api/admin/targets/0", %{title: "Nope"}) |> json_response(404)
    assert missing["error"] == "not_found"
  end

  defp freeze!(marketer, target_id) do
    sequence =
      %MediaSequence{}
      |> MediaSequence.changeset(%{title: "Rename sequence", marketer_id: marketer.id})
      |> Repo.insert!()

    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    %Campaign{}
    |> Campaign.changeset(%{
      marketer_id: marketer.id,
      target_id: target_id,
      media_sequence_id: sequence.id,
      title: "Live",
      start_date: now,
      launched_at: now
    })
    |> Repo.insert!()
  end

  defp audit_row(action, id) do
    Repo.one(
      from a in TraitAuditEntry,
        where: a.action == ^action and fragment("(?->>'id')::bigint = ?", a.after, ^id),
        order_by: [desc: a.id],
        limit: 1
    )
  end
end
