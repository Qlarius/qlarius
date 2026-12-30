defmodule QlariusWeb.Widgets.WalletStripTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts.Scope
  alias QlariusWeb.Components.CustomComponentsMobile
  alias QlariusWeb.Components.WalletBalance
  alias QlariusWeb.Widgets.Arcade.Components
  alias QlariusWeb.Widgets.UnauthCTA

  describe "wallet_balance/1" do
    test "a labelled pill shows a wallet icon and the amount, with the label as its name" do
      html =
        render_component(&WalletBalance.wallet_balance/1,
          id: "w",
          balance: Decimal.new("40.67"),
          footer_label: "WALLET"
        )

      assert html =~ "wallet-balance-pill--labelled"
      assert html =~ "wallet-balance-pill--link"
      assert html =~ ~s(href="/wallet")
      assert html =~ ~s(target="_blank")
      assert html =~ "hero-wallet"
      assert html =~ ~s(aria-label="Wallet")
      assert html =~ "$40.67"
      # The amount is the only text, so WalletPulse can read it
      refute html =~ ">WALLET<"
    end

    test "dialogs can drop the icon and keep the label" do
      html =
        render_component(&WalletBalance.wallet_balance/1,
          id: "w",
          balance: Decimal.new("40.67"),
          footer_label: "WALLET",
          icon?: false
        )

      assert html =~ "wallet-balance-pill--labelled"
      assert html =~ ~s(aria-label="Wallet")
      refute html =~ "hero-wallet"
      refute html =~ ~s(href="/wallet")
    end

    test "app header labelled pills keep the icon without nesting an inner anchor" do
      html =
        render_component(&WalletBalance.wallet_balance/1,
          id: "w",
          balance: Decimal.new("15.07"),
          footer_label: "WALLET",
          link?: false
        )

      assert html =~ "wallet-balance-pill--labelled"
      assert html =~ "hero-wallet"
      assert html =~ "$15.07"
      refute html =~ "wallet-balance-pill--link"
      refute html =~ ~s(href="/wallet")
    end

    test "unlabelled pills stay a plain amount" do
      html = render_component(&WalletBalance.wallet_balance/1, id: "w", balance: Decimal.new("5"))

      refute html =~ "wallet-balance-pill--labelled"
      refute html =~ "hero-wallet"
      refute html =~ ~s(href="/wallet")
    end
  end

  describe "tag_count/1" do
    test "renders a YouData pill with a tag icon and tabular count" do
      html = render_component(&CustomComponentsMobile.tag_count/1, count: 42)

      assert html =~ "tag-count-pill"
      assert html =~ "hero-tag"
      assert html =~ ">42<"
      assert html =~ ~r/class="sr-only">\s*42 tags\s*</
      refute html =~ "<a "
    end

    test "links when given a path" do
      html =
        render_component(&CustomComponentsMobile.tag_count/1,
          count: 1,
          navigate: "/me_file_builder"
        )

      assert html =~ ~s(href="/me_file_builder")
      assert html =~ ~r/class="sr-only">\s*1 tag\s*</
    end
  end

  describe "wallet_strip/1" do
    test "the pill and top up sit together; the top up menu is compact rows" do
      html =
        render_component(&Components.wallet_strip/1,
          id: "strip",
          balance: Decimal.new("40.67"),
          offered_amount: Decimal.new("1.14"),
          ads_count: 9,
          daily_gift_available?: true
        )

      assert html =~ "wallet-strip-tray__row"
      refute html =~ "hero-arrow"
      assert html =~ "$1.64"
      assert html =~ "Top up wallet"
      assert html =~ "topup-row"
      assert html =~ ~s(id="strip-sponster-open")
      assert html =~ "hero-eye"
      assert html =~ "Sponster"
      assert html =~ "topup-row__badge"
      assert html =~ ~r/<span[^>]*class="topup-row__badge"[^>]*>\s*9\s*<\/span>/
      assert html =~ ~r/class="sr-only">\s*9 ads ready\s*</
      assert html =~ "+$1.14"
      assert html =~ "Daily gift"
      assert html =~ "+$0.50"
      refute html =~ "topup-row__hint"
      refute html =~ "Free once a day"
      refute html =~ "Add funds with a card"
    end

    test "a used daily gift is a disabled row" do
      html =
        render_component(&Components.wallet_strip/1,
          id: "strip",
          balance: Decimal.new("1"),
          offered_amount: Decimal.new("0"),
          ads_count: 0,
          daily_gift_available?: false
        )

      assert html =~ ~s(id="strip-sponster-open-disabled")
      refute html =~ "topup-row__badge"
      refute html =~ "topup-row__amount"
      assert html =~ ~r/class="topup-row__status">\s*No ads\s*</
      assert html =~ ~r/class="topup-row__status">\s*Collected\s*</
      assert html =~ ~r/phx-click="daily-gift"[^>]*disabled|disabled[^>]*phx-click="daily-gift"/
      assert html =~ ~s(title="Collected. Back 24 hours after your claim.")
    end
  end

  test "anonymous strip shows READY and a Connect button with its own arrow" do
    html = render_component(&UnauthCTA.wallet_strip_or_connect/1, scope: %Scope{}, id: "anon")

    assert html =~ "READY"
    assert html =~ "wallet-strip-tray__row"
    assert html =~ "hero-arrow-left"
    refute html =~ "hero-arrow-long-left"
    assert html =~ "Connect"
  end
end
