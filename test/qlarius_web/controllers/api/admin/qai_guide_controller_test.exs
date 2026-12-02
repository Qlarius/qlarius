defmodule QlariusWeb.Api.Admin.QaiGuideControllerTest do
  use QlariusWeb.ConnCase, async: false

  alias Qlarius.Accounts.{AdminApiTokens, User}
  alias Qlarius.Qai.{Guide, Guides}
  alias Qlarius.Repo
  alias Qlarius.System, as: QlariusSystem

  setup do
    admin =
      %User{}
      |> User.registration_changeset(%{
        "alias" => "qai-guide-api-admin-#{System.unique_integer([:positive])}"
      })
      |> Ecto.Changeset.put_change(:role, "admin")
      |> Repo.insert!()

    {:ok, _token, raw} = AdminApiTokens.issue(admin, "test")
    %{token: raw, admin: admin}
  end

  defp authed(token), do: build_conn() |> put_req_header("authorization", "Bearer #{token}")

  test "requires admin bearer auth", %{} do
    conn = build_conn() |> get(~p"/api/admin/qai_guides")
    assert conn.status == 401

    demoted =
      %User{}
      |> User.registration_changeset(%{
        "alias" => "qai-guide-api-user-#{System.unique_integer([:positive])}"
      })
      |> Ecto.Changeset.put_change(:role, "admin")
      |> Repo.insert!()

    {:ok, _token, demoted_raw} = AdminApiTokens.issue(demoted, "test")

    demoted
    |> Ecto.Changeset.change(role: "user")
    |> Repo.update!()

    conn = authed(demoted_raw) |> get(~p"/api/admin/qai_guides")
    assert conn.status == 403
  end

  test "agent_guide documents qai_guides in markdown and JSON", %{token: token} do
    md =
      token
      |> authed()
      |> get(~p"/api/admin/agent_guide?topic=qai_guides")
      |> response(200)

    assert md =~ "# Qai guides"
    assert md =~ "POST /api/admin/qai_guides/sync"
    assert md =~ "QAI_PUBLIC_GUIDES_URL"

    body =
      token
      |> authed()
      |> get(~p"/api/admin/agent_guide?topic=qai_guides&format=json")
      |> json_response(200)

    assert "qai_guides" in body["topics"]
    assert Enum.any?(body["endpoints"], &(&1["path"] == "/api/admin/qai_guides"))
    assert Enum.any?(body["endpoints"], &(&1["path"] == "/api/admin/qai_guides/prompt_preview"))
    assert Enum.any?(body["endpoints"], &(&1["path"] == "/api/admin/qai_guides/sync"))
  end

  test "lists, filters, shows by id or slug, and previews prompt", %{token: token} do
    {:ok, pub} =
      Guides.create_guide(%{
        slug: "api-test-public",
        title: "API Public Guide",
        summary: "Accurate tags earn stronger offers.",
        body_markdown: "Public body markdown.",
        audience: "public",
        always_in_prompt: false,
        published: true,
        display_order: 15
      })

    {:ok, rule} =
      Guides.create_guide(%{
        slug: "api-test-rule",
        title: "API Coaching Rule",
        summary: "Always-on coaching guardrail.",
        body_markdown: "Never tell users to stuff tags.",
        audience: "qai_only",
        always_in_prompt: true,
        published: true,
        display_order: 2
      })

    {:ok, _} =
      QlariusSystem.set_global_variable(
        "QAI_PUBLIC_GUIDES_URL",
        "https://qadabra.co/guides/{slug}"
      )

    list_body =
      token
      |> authed()
      |> get(~p"/api/admin/qai_guides?audience=qai_only&always_in_prompt=true")
      |> json_response(200)

    assert list_body["public_url_var"] == "QAI_PUBLIC_GUIDES_URL"
    assert list_body["public_guides_url"] == "https://qadabra.co/guides/{slug}"
    assert Enum.any?(list_body["guides"], &(&1["slug"] == rule.slug))
    refute Enum.any?(list_body["guides"], &(&1["slug"] == pub.slug))

    # Show by numeric id
    by_id =
      token
      |> authed()
      |> get(~p"/api/admin/qai_guides/#{pub.id}")
      |> json_response(200)

    assert by_id["qai_guide"]["slug"] == "api-test-public"
    assert by_id["qai_guide"]["public_url"] == "https://qadabra.co/guides/api-test-public"

    # Show by slug
    by_slug =
      token
      |> authed()
      |> get(~p"/api/admin/qai_guides/#{rule.slug}")
      |> json_response(200)

    assert by_slug["qai_guide"]["id"] == rule.id
    assert is_nil(by_slug["qai_guide"]["public_url"])

    # Missing returns 404
    missing =
      token
      |> authed()
      |> get(~p"/api/admin/qai_guides/does-not-exist")
      |> json_response(404)

    assert missing["error"] == "not_found"

    # Prompt preview
    preview =
      token
      |> authed()
      |> get(~p"/api/admin/qai_guides/prompt_preview")
      |> json_response(200)

    assert preview["always_in_prompt_count"] >= 1
    assert preview["on_demand_count"] >= 1
    assert preview["prompt_section"] =~ "Never tell users to stuff tags."
    assert preview["prompt_section"] =~ "https://qadabra.co/guides/api-test-public"
  end

  test "supports dry_run and full CRUD by slug or id", %{token: token} do
    before_count = Repo.aggregate(Guide, :count)

    # Dry-run create writes nothing
    dry_create =
      token
      |> authed()
      |> post(~p"/api/admin/qai_guides", %{
        title: "Agent Coaching Update",
        summary: "Test dry run create",
        body_markdown: "Accurate depth wins.",
        audience: "public",
        dry_run: true
      })
      |> json_response(200)

    assert dry_create["dry_run"] == true
    assert dry_create["result"] == "would_create"
    assert dry_create["qai_guide"]["slug"] == "agent-coaching-update"
    assert Repo.aggregate(Guide, :count) == before_count

    # Real create returns 201
    created =
      token
      |> authed()
      |> post(~p"/api/admin/qai_guides", %{
        title: "Agent Coaching Update",
        summary: "Test real create",
        body_markdown: "Accurate depth wins.",
        audience: "public"
      })
      |> json_response(201)

    slug = created["qai_guide"]["slug"]
    assert slug == "agent-coaching-update"
    assert Repo.aggregate(Guide, :count) == before_count + 1

    # Invalid create returns 422
    invalid =
      token
      |> authed()
      |> post(~p"/api/admin/qai_guides", %{
        title: "Bad Audience",
        body_markdown: "Body",
        audience: "invalid_audience"
      })
      |> json_response(422)

    assert invalid["error"] == "invalid"
    assert invalid["errors"]["audience"]

    # Dry-run update by slug writes nothing
    dry_update =
      token
      |> authed()
      |> patch(~p"/api/admin/qai_guides/#{slug}", %{
        title: "Revised Title",
        dry_run: true
      })
      |> json_response(200)

    assert dry_update["dry_run"] == true
    assert dry_update["result"] == "would_update"
    assert "title" in dry_update["changes"]
    assert Guides.get_guide_by_slug(slug).title == "Agent Coaching Update"

    # Real update by slug
    updated =
      token
      |> authed()
      |> patch(~p"/api/admin/qai_guides/#{slug}", %{
        title: "Revised Title",
        body_markdown: "Honest, specific, fresh tags optimize usefulness and revenue."
      })
      |> json_response(200)

    assert updated["result"] == "updated"
    assert updated["qai_guide"]["title"] == "Revised Title"

    # Revisions endpoint returns audit history
    revs =
      token
      |> authed()
      |> get(~p"/api/admin/qai_guides/#{slug}/revisions")
      |> json_response(200)

    assert revs["count"] >= 2

    assert Enum.any?(
             revs["revisions"],
             &(&1["action"] == "updated" and &1["actor_type"] == "admin_api")
           )

    assert Guides.get_guide_by_slug(slug).body_markdown =~
             "Honest, specific, fresh tags optimize usefulness and revenue."

    # Dry-run delete writes nothing
    dry_delete =
      token
      |> authed()
      |> delete(~p"/api/admin/qai_guides/#{slug}", %{dry_run: true})
      |> json_response(200)

    assert dry_delete["dry_run"] == true
    assert dry_delete["result"] == "would_delete"
    assert Guides.get_guide_by_slug(slug) != nil

    # Real delete
    deleted =
      token
      |> authed()
      |> delete(~p"/api/admin/qai_guides/#{slug}")
      |> json_response(200)

    assert deleted["result"] == "deleted"
    assert is_nil(Guides.get_guide_by_slug(slug))
  end

  test "POST /api/admin/qai_guides/sync returns not_configured cleanly when URL is unset", %{
    token: token
  } do
    body =
      token
      |> authed()
      |> post(~p"/api/admin/qai_guides/sync", %{})
      |> json_response(200)

    assert body["status"] == "not_configured"
    assert body["public_url_var"] == "QAI_PUBLIC_GUIDES_URL"
  end
end
