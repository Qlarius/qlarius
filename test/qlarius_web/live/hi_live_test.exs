defmodule QlariusWeb.HiLiveTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Qlarius.AccountsFixtures, only: [user_fixture: 0]

  @desktop %{"is_pwa" => false, "in_iframe" => false, "is_mobile" => false}
  @phone %{@desktop | "is_mobile" => true}

  test "desktop visitors see the manifesto, then Connect keeps their referral code", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/?ref=friend123")
    assert html =~ "Welcome to Qadabra"

    assert render_hook(view, "pwa_detected", @desktop) =~ "This screen belongs to you."

    view |> element("button", "Agreed. Let's go!") |> render_click()
    refute render(view) =~ "This screen belongs to you."

    view |> element("button", "Connect") |> render_click()
    assert_redirect(view, ~p"/connect?ref=friend123")
  end

  test "phone visitors choose between installing and the browser", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    render_hook(view, "pwa_detected", @phone)
    view |> element("button", "Agreed. Let's go!") |> render_click()

    assert has_element?(view, "button", "Install")
    assert has_element?(view, "button", "Continue in browser")
  end

  test "signed-in visitors go to Home", %{conn: conn} do
    {:ok, view, _html} = conn |> log_in_user(user_fixture()) |> live(~p"/")

    render_hook(view, "pwa_detected", @desktop)
    assert_redirect(view, ~p"/home")
  end
end
