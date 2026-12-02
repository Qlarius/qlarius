defmodule QlariusWeb.Admin.QaiGuidesLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Qlarius.Qai.Guides
  alias Qlarius.Repo

  setup %{conn: conn} do
    {:ok, %{user: user}} =
      Qlarius.Accounts.register_new_user(%{
        alias: "qai-guides-admin-#{System.unique_integer([:positive])}"
      })

    user = user |> Ecto.Changeset.change(role: "admin") |> Repo.update!()

    %{conn: log_in_user(conn, user), user: user}
  end

  test "lists, creates, edits with markdown preview, and deletes guides", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/admin/qai_guides")

    assert html =~ "Qai Guides &amp; FAQ"

    # Create a new guide
    view |> element("button", "New guide") |> render_click()

    view
    |> form("#qai-guide-form", %{
      guide: %{
        title: "Admin Created Guide",
        slug: "admin-created-guide",
        summary: "Created from admin UI",
        audience: "public",
        display_order: "15",
        published: "true",
        always_in_prompt: "false",
        body_markdown: "### Heading\nHonest tags win."
      }
    })
    |> render_submit()

    guide = Guides.get_guide_by_slug("admin-created-guide")
    assert guide != nil
    assert guide.title == "Admin Created Guide"

    # Edit while toggling preview and saving
    view
    |> element("#guide-#{guide.id} button", "Edit")
    |> render_click()

    view |> element("button", "Preview rendered Markdown") |> render_click()
    assert render(view) =~ "Honest tags win."

    view
    |> form("#qai-guide-form", %{
      guide: %{
        title: "Admin Updated Guide",
        summary: "Updated summary"
      }
    })
    |> render_submit()

    updated = Guides.get_guide!(guide.id)
    assert updated.title == "Admin Updated Guide"
    assert updated.body_markdown =~ "Honest tags win."

    # Delete guide
    view
    |> element("#guide-#{guide.id} button", "Delete")
    |> render_click()

    assert is_nil(Guides.get_guide_by_slug("admin-created-guide"))
  end
end
