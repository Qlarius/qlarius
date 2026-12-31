defmodule QlariusWeb.Widgets.ArqadeSingleLayoutTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest
  import QlariusWeb.Widgets.Arcade.Components

  alias Qlarius.Tiqit.Arcade.{Catalog, ContentGroup, ContentPiece}

  defp render_layout(description) do
    assigns = %{
      piece: %ContentPiece{id: 7, title: "Episode 1", description: description},
      group: %ContentGroup{catalog: %Catalog{creator: %Qlarius.Creators.Creator{}}}
    }

    rendered_to_string(~H"""
    <.single_piece_layout piece={@piece} group={@group}>
      <button>Buy</button>
    </.single_piece_layout>
    """)
  end

  test "a long description gets the Show full popover with the whole text" do
    html = render_layout(String.duplicate("word ", 200) <> "ending")

    assert html =~ "Show full"
    assert html =~ ~s(id="arqade-single-desc-7")
    assert html =~ "arqade-single__description"
    refute html =~ "arqade-single__toggle--narrow"
    assert html =~ "<button>Buy</button>"
  end

  test "the full text starts on the first line of the popover" do
    text = String.duplicate("word ", 200) <> "ending"

    [full] =
      text |> render_layout() |> Floki.parse_fragment!() |> Floki.find("p.whitespace-pre-line")

    assert Floki.text(full) == text
  end

  test "a description that fits the wide layout only offers Show full on narrow ones" do
    html = render_layout(String.duplicate("word ", 40))

    assert html =~ "Show full"
    assert html =~ "arqade-single__toggle--narrow"
  end

  test "short and missing descriptions have no Show full" do
    refute render_layout("Short.") =~ "Show full"
    refute render_layout(nil) =~ "arqade-single__description"
  end

  test "the Tiqit line uses the horizontal logo" do
    html = render_component(&access_via_tiqit/1, [])

    assert html =~ "Access via"
    assert html =~ "Tiqit_logo_color_horiz.svg"
  end
end
