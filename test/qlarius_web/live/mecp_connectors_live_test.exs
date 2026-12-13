defmodule QlariusWeb.MeCPConnectorsLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures
  import Qlarius.WidgetAuthFixtures

  alias Qlarius.Accounts
  alias Qlarius.MeCP.Grants

  test "the settings panel shows visible levels and switches only the selected connection", %{
    conn: conn
  } do
    user = registered_user_fixture()
    file = Accounts.get_me_file_by_user_id(user.id)
    client = insert_client!(%{name: "Connected assistant", client_type: "byo_assistant"})
    grant = insert_grant!(file, client, %{user_id: user.id})
    other = insert_grant!(file, client, %{user_id: user.id, tier: 2})
    revoked = insert_grant!(file, client, %{user_id: user.id})
    {:ok, _} = Grants.revoke_grant(revoked)

    {:ok, view, _} = conn |> log_in_user(user) |> live(~p"/settings?setting=ai_connectors")
    switch = "#include-very-personal-#{grant.id}"
    levels = "#visible-levels-#{grant.id}"

    assert has_element?(view, "#{switch}[aria-checked=false]", "Include Very personal tags")
    assert has_element?(view, levels, "0 Everyday · 1 Personal")
    refute has_element?(view, levels, "2 Very personal")
    refute has_element?(view, "#include-very-personal-#{revoked.id}")

    view |> element(switch) |> render_click()
    assert has_element?(view, "#{switch}[aria-checked=true]")
    assert has_element?(view, levels, "2 Very personal")
    assert Grants.get_grant!(grant.id).include_very_personal
    refute Grants.get_grant!(other.id).include_very_personal
    refute has_element?(view, "#visible-levels-#{other.id}", "2 Very personal")

    view |> element(switch) |> render_click()
    refute has_element?(view, levels, "2 Very personal")
    refute Grants.get_grant!(grant.id).include_very_personal
  end
end
