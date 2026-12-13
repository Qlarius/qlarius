defmodule QlariusWeb.Components.TraitComponentsSkipTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias QlariusWeb.Components.TraitComponents

  test "inline Skip is an outlined pill button with its own phx-click" do
    html =
      render_component(&TraitComponents.inline_skip_button/1,
        parent_trait_id: 42,
        class: "self-center"
      )

    assert html =~ ~s(phx-click="skip_parent_trait")
    assert html =~ ~s(phx-value-id="42")
    assert html =~ ~s(class="mefile-skip self-center")
    assert html =~ ~r/>\s*Skip\s*<\/button>/
    refute html =~ "btn-ghost"
  end

  test "blank Very personal cards keep the inline Skip button" do
    html =
      render_component(&TraitComponents.trait_tag/1,
        parent_trait_id: 7,
        parent_trait_name: "Preferred Music Genres",
        sensitivity_score: 2,
        tags_traits: [],
        editable: true,
        skip_trait_id: 99
      )

    assert html =~ ~s(phx-click="skip_parent_trait")
    assert html =~ ~s(class="mefile-skip ml-auto")
    assert html =~ ~r/>\s*Skip\s*<\/button>/
    assert html =~ ~s(data-sensitivity-score="2")
    assert html =~ "Very personal"
  end
end
