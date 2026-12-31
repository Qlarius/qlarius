defmodule QlariusWeb.Components.TiqitExpirationCountdownTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias QlariusWeb.Components.TiqitExpirationCountdown

  @minute 60
  @hour 3_600
  @day 86_400

  test "time left uses the two largest units, with seconds only near the end" do
    for {seconds, text} <- [
          {29 * @day + 23 * @hour, "29d 23h"},
          {2 * @day + 5 * @minute, "2d"},
          {2 * @hour + 59 * @minute + 30, "2h 59m"},
          {3 * @hour, "3h"},
          {24 * @minute + 40, "24m"},
          {9 * @minute + 12, "9m 12s"},
          {5 * @minute, "5m"},
          {12, "12s"}
        ] do
      assert TiqitExpirationCountdown.format_remaining(seconds) == text
    end
  end

  test "the badge has its text before JavaScript runs" do
    html = badge(DateTime.add(DateTime.utc_now(), 2 * @hour + 30 * @minute + 30))

    assert display(html) == "2h 30m left"
    refute html =~ "is-ending"
  end

  test "the badge turns amber for the last 30 minutes" do
    assert badge(DateTime.add(DateTime.utc_now(), 20 * @minute)) =~ "is-ending"
  end

  test "an expired badge says only that" do
    html = badge(DateTime.add(DateTime.utc_now(), -5))

    assert display(html) == "Expired"
    refute html =~ "is-ending"
  end

  test "no expiry reads as lifetime access, with nothing to count down" do
    html = badge(nil)

    assert html =~ "Lifetime access"
    refute html =~ "phx-hook"
  end

  test "text drops its surrounding words once the time runs out" do
    render = fn seconds ->
      (&TiqitExpirationCountdown.text/1)
      |> render_component(
        expires_at: DateTime.add(DateTime.utc_now(), seconds),
        prefix: "auto-fleets in ",
        expired: "AutoFleet pending"
      )
      |> display()
    end

    assert render.(5 * @hour + 30) == "auto-fleets in 5h"
    assert render.(-5) == "AutoFleet pending"
  end

  defp badge(expires_at) do
    render_component(&TiqitExpirationCountdown.badge/1, expires_at: expires_at)
  end

  defp display(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("[data-countdown-display]")
    |> LazyHTML.text()
  end
end
