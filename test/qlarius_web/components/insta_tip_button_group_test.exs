defmodule QlariusWeb.Components.InstaTipButtonGroupTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias QlariusWeb.CoreComponents

  test "shows tippable-balance notice under coins when any amount is disabled" do
    html =
      render_component(&CoreComponents.insta_tip_button_group/1,
        amounts: ["0.25", "0.50", "1.00", "2.00"],
        wallet_balance: Decimal.new("2.30"),
        available_to_tip: Decimal.new("0.30"),
        recipient_id: 42
      )

    expected =
      "Only #{QlariusWeb.Money.format_usd(Decimal.new("0.30"))} is available for tipping. Wallet credit is excluded."

    assert html =~ expected
    assert html =~ ~s(phx-value-amount="0.25")
    assert html =~ ~s(disabled)
    refute html =~ ~s(aria-hidden="true")
    refute html =~ "invisible"
    refute html =~ ~s(title="#{expected}")
    refute html =~ "Only $2.30 is available for tipping."
  end

  test "reserves notice height but hides it when every amount is affordable" do
    html =
      render_component(&CoreComponents.insta_tip_button_group/1,
        amounts: ["0.25", "0.50"],
        wallet_balance: Decimal.new("5.00"),
        available_to_tip: Decimal.new("1.00"),
        recipient_id: 7
      )

    expected =
      "Only #{QlariusWeb.Money.format_usd(Decimal.new("1.00"))} is available for tipping. Wallet credit is excluded."

    assert html =~ expected
    assert html =~ "invisible"
    assert html =~ ~s(aria-hidden="true")
    refute html =~ "disabled"
    refute html =~ ~s(title=)
  end
end
