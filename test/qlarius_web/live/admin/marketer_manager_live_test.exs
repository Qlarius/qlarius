defmodule QlariusWeb.Admin.MarketerManagerLiveTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Qlarius.AccountsFixtures, only: [user_fixture: 1]
  import Qlarius.TargetingFixtures, only: [marketer_fixture: 1]

  alias Qlarius.Accounts.Marketer
  alias Qlarius.Repo

  setup %{conn: conn} do
    marketer = marketer_fixture(%{business_name: unique_name("Corner Bakery")})
    %{conn: log_in_user(conn, user_fixture(%{role: "admin"})), marketer: marketer}
  end

  test "lists marketers and narrows them by search", %{conn: conn, marketer: marketer} do
    other = marketer_fixture(%{business_name: unique_name("Bike Shop")})
    {:ok, view, _html} = live(conn, ~p"/admin/marketers")

    assert has_element?(view, "#marketers-table", marketer.business_name)
    assert has_element?(view, "#marketers-table", other.business_name)

    render_change(view, "search", %{"query" => String.upcase(marketer.business_name)})

    assert has_element?(view, "#marketers-table", marketer.business_name)
    refute has_element?(view, "#marketers-table", other.business_name)
  end

  test "creates a marketer and opens its page", %{conn: conn} do
    name = unique_name("New Cafe")
    {:ok, view, _html} = live(conn, ~p"/admin/marketers/new")

    view |> form("#marketer-form", marketer: %{business_name: name}) |> render_submit()

    created = Repo.get_by!(Marketer, business_name: name)
    assert_redirect(view, ~p"/admin/marketers/#{created}")
  end

  test "keeps the form open when the name is blank", %{conn: conn, marketer: marketer} do
    {:ok, view, _html} = live(conn, ~p"/admin/marketers/#{marketer}/edit")

    html = view |> form("#marketer-form", marketer: %{business_name: ""}) |> render_submit()

    assert html =~ "can&#39;t be blank"
    assert Repo.reload!(marketer).business_name == marketer.business_name
  end

  test "updates a marketer", %{conn: conn, marketer: marketer} do
    name = unique_name("Renamed")
    {:ok, view, _html} = live(conn, ~p"/admin/marketers/#{marketer}/edit")

    view |> form("#marketer-form", marketer: %{business_name: name}) |> render_submit()

    assert_redirect(view, ~p"/admin/marketers/#{marketer}")
    assert Repo.reload!(marketer).business_name == name
  end

  test "deletes a marketer", %{conn: conn, marketer: marketer} do
    {:ok, view, _html} = live(conn, ~p"/admin/marketers/#{marketer}")

    view |> element("a[phx-click=delete]") |> render_click()

    assert_redirect(view, ~p"/admin/marketers")
    refute Repo.reload(marketer)
  end

  defp unique_name(name), do: "#{name} #{System.unique_integer([:positive])}"
end
