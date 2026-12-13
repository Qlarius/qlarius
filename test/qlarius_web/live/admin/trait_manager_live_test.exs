defmodule QlariusWeb.Admin.TraitManagerLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures
  import Qlarius.WidgetAuthFixtures

  alias Qlarius.Repo
  alias Qlarius.YouData.TraitAudit

  test "an admin can set and reset a parent's sensitivity and both edits are audited", %{
    conn: conn
  } do
    admin = registered_user_fixture() |> Ecto.Changeset.change(role: "admin") |> Repo.update!()

    parent =
      insert_category!("Hobbies")
      |> insert_trait!("Interests")
      |> Ecto.Changeset.change(input_type: "single_select")
      |> Repo.update!()

    child = insert_trait!(nil, "Gardening", parent_trait_id: parent.id)
    {:ok, view, _html} = conn |> log_in_user(admin) |> live(~p"/admin/traits")
    view |> element("button[phx-value-id='#{parent.id}']") |> render_click()

    for {old, new} <- [{0, 2}, {2, 0}] do
      view |> element("[phx-click='edit_parent_trait']") |> render_click()

      assert has_element?(view, "#trait_sensitivity_score option[value='#{old}'][selected]")
      assert has_element?(view, "#trait-sensitivity-hint", "How private a tag may feel")

      view
      |> form("form[phx-submit='save_parent_trait']", trait: %{sensitivity_score: to_string(new)})
      |> render_submit()

      assert Repo.reload!(parent).sensitivity_score == new
      assert render(view) =~ "Sensitivity: #{new}"
    end

    assert [reset, raised] = TraitAudit.list(parent.id)
    assert reset.token_label == "admin:#{admin.id}"
    assert reset.before == %{"sensitivity_score" => 2}
    assert reset.after == %{"sensitivity_score" => 0}
    assert raised.after == reset.before

    view
    |> element("[phx-value-id='#{child.id}'][aria-label='Edit child trait']")
    |> render_click()

    refute has_element?(view, "select[name='trait[sensitivity_score]']")
  end
end
