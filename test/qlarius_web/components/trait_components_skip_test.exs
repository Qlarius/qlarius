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

  test "blank cards keep the inline Skip button without a sensitivity indicator" do
    html =
      render_component(&TraitComponents.trait_tag/1,
        parent_trait_id: 7,
        parent_trait_name: "Preferred Music Genres",
        tags_traits: [],
        editable: true,
        skip_trait_id: 99
      )

    assert html =~ ~s(phx-click="skip_parent_trait")
    assert html =~ ~s(class="mefile-skip ml-auto")
    assert html =~ ~r/>\s*Skip\s*<\/button>/
    refute html =~ "data-sensitivity-score"
  end
end
