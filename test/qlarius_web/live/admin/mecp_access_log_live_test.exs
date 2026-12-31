defmodule QlariusWeb.Admin.MeCPAccessLogLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures
  import Qlarius.WidgetAuthFixtures

  alias Qlarius.{Accounts, MeCP}

  test "the access log masks the grant owner's alias", %{conn: conn} do
    admin = registered_user_fixture(%{role: "admin"})
    owner = registered_user_fixture(%{alias: "Snowbird-1234"})
    file = Accounts.get_me_file_by_user_id(owner.id)
    grant = insert_grant!(file, insert_client!(), %{user_id: owner.id})
    assert {:ok, _} = MeCP.request_capsule(grant)

    {:ok, view, html} = conn |> log_in_user(admin) |> live(~p"/admin/mecp_access_log")
    assert has_element?(view, "#mecp-access-events", "Sn••••••-1234")
    refute html =~ owner.alias
  end
end
