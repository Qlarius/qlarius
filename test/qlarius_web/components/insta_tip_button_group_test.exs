defmodule QlariusWeb.Components.InstaTipButtonGroupTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias QlariusWeb.CoreComponents

  test "always shows tippable amount and excluded wallet credit under the coins" do
    html =
      render_component(&CoreComponents.insta_tip_button_group/1,
        amounts: ["0.25", "0.50", "1.00", "2.00"],
        wallet_balance: Decimal.new("2.12"),
        available_to_tip: Decimal.new("0.12"),
        recipient_id: 42
      )

    assert html =~ ~s(class="mt-3 text-center text-xs text-base-content/50")
    assert html =~ ~s(<span class="font-semibold">)
    assert html =~ "$0.12"
    assert html =~ "available for tipping."
    assert html =~ "$2.00 wallet credit excluded."
    assert html =~ ~s(disabled)
    assert html =~ "cursor-not-allowed"
    assert html =~ "pointer-events-none"
    refute html =~ "invisible"
    refute html =~ ~s(aria-hidden="true")
    refute html =~ "Only $"
  end

  test "still shows the notice when every amount is affordable" do
    html =
      render_component(&CoreComponents.insta_tip_button_group/1,
        amounts: ["0.25", "0.50"],
        wallet_balance: Decimal.new("5.00"),
        available_to_tip: Decimal.new("5.00"),
        recipient_id: 7
      )

    assert html =~ ~s(class="mt-3 text-center text-xs text-base-content/50")
    assert html =~ ~s(<span class="font-semibold">)
    assert html =~ "$5.00"
    assert html =~ "available for tipping."
    assert html =~ "$0.00 wallet credit excluded."
    refute html =~ "disabled"
    refute html =~ "cursor-not-allowed"
    refute html =~ "pointer-events-none"
    refute html =~ "invisible"
    refute html =~ ~s(aria-hidden="true")
  end
end
