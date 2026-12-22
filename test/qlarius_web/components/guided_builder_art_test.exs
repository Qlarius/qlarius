defmodule QlariusWeb.Components.GuidedBuilderArtTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias QlariusWeb.Components.GuidedBuilder

  # The first image shows in light mode, the second in dark mode.
  defp shown(art) do
    html = render_component(&GuidedBuilder.category_art/1, art: art, class: "guided-art")
    images = html |> LazyHTML.from_fragment() |> LazyHTML.query("img")

    Enum.zip(LazyHTML.attribute(images, "class"), LazyHTML.attribute(images, "src"))
  end

  test "one image serves both modes, whichever it is" do
    for {theme, url} <- [{"light", "/only-light"}, {"dark", "/only-dark"}] do
      assert shown(%{theme => url}) == [{"dark:hidden", url}, {"hidden dark:block", url}]
    end
  end

  test "with two images, each mode shows its own" do
    assert shown(%{"light" => "/l", "dark" => "/d"}) ==
             [{"dark:hidden", "/l"}, {"hidden dark:block", "/d"}]
  end

  test "with no image, the card has no image slot" do
    assert shown(nil) == []
    assert shown(%{}) == []
  end
end
