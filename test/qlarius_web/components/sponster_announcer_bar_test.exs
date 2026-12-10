defmodule QlariusWeb.Components.SponsterAnnouncerBarTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts.Scope

  test "wide and narrow tracks use one height and the bounce image" do
    html =
      render_component(&QlariusWeb.Components.SponsterAnnouncerBar.sponster_announcer_bar/1, %{
        anon_display: :promo,
        promo_wide_slides: ["https://example.com/wide.png"],
        promo_narrow_slides: ["https://example.com/narrow.png"],
        promo_max_height: 96,
        promo_bounce_url: "/images/custom-bounce.png"
      })

    assert html =~ "https://example.com/wide.png"
    assert html =~ "https://example.com/narrow.png"
    assert html =~ "height: 96px"
    assert html =~ "/images/custom-bounce.png"
    assert html =~ "md:hidden"
    assert html =~ "max-md:hidden"
    assert html =~ "object-bottom"
  end

  test "a missing sequence keeps the built-in banners and the quarter" do
    html =
      render_component(&QlariusWeb.Components.SponsterAnnouncerBar.sponster_announcer_bar/1, %{
        anon_display: :promo
      })

    assert html =~ "DontReadThis_640.png"
    assert html =~ "LifeSponsored_640.png"
    assert html =~ "SellYourAttention_640.png"
    assert html =~ "/images/sponster_us_quarter.png"
    assert html =~ "height: 80px"
  end

  test "authenticated toggle renders positive offered total as Sponster-green +$" do
    html =
      render_component(&QlariusWeb.Components.SponsterAnnouncerBar.sponster_announcer_bar/1, %{
        current_scope: %Scope{
          user: %{id: 1},
          wallet_balance: Decimal.new("4.15"),
          ads_count: 27,
          offered_amount: Decimal.new("3.26")
        }
      })

    assert html =~ "27 ads"
    assert html =~ "w-px bg-base-content/20"
    refute html =~ "•"
    assert html =~ "+$3.26"
    assert html =~ "text-sponster-600 dark:text-sponster-400"
  end

  test "authenticated toggle omits + prefix when offered total is zero" do
    html =
      render_component(&QlariusWeb.Components.SponsterAnnouncerBar.sponster_announcer_bar/1, %{
        current_scope: %Scope{
          user: %{id: 1},
          wallet_balance: Decimal.new("4.15"),
          ads_count: 0,
          offered_amount: Decimal.new("0.00")
        }
      })

    assert html =~ "0 ads"
    assert html =~ "w-px bg-base-content/20"
    assert html =~ "$0.00"
    refute html =~ "+$0.00"
  end
end
