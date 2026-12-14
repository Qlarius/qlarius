defmodule QlariusWeb.QlinkSupportLiveTest do
  use QlariusWeb.ConnCase, async: true

  test "a signed-out visit is sent to Connect", %{conn: conn} do
    conn = get(conn, "/qlink/support")
    assert redirected_to(conn) == "/connect"
  end
end
