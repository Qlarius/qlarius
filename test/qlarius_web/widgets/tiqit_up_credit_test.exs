defmodule QlariusWeb.Widgets.TiqitUpCreditTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.Tiqit.Arcade.{Catalog, ContentGroup, ContentPiece, TiqitClass}
  alias QlariusWeb.Components.GiftModalComponents
  alias QlariusWeb.Widgets.Arcade.Components

  test "one total covers the grid when only the series column has prices" do
    text = grid_text(catalog_classes: [], group: {"0.90", 2}, catalog: {"1.35", 3})

    assert text =~ "Tiqit Up credit 2 active tiqits −$0.90"
    refute text =~ "1.35"
  end

  test "a single tiqit is not pluralized" do
    assert grid_text(catalog_classes: [], group: {"0.45", 1}) =~ "1 active tiqit −$0.45"
  end

  test "matching series and catalog credits collapse into one total" do
    text = grid_text(group: {"0.90", 2}, catalog: {"0.9", 2})

    assert text =~ "Tiqit Up credit 2 active tiqits −$0.90"
    assert length(String.split(text, "active tiqits")) == 2
  end

  test "different credits are listed for each column" do
    text = grid_text(group: {"0.90", 2}, catalog: {"1.35", 3})

    assert text =~ "Entire series 2 active tiqits −$0.90"
    assert text =~ "Entire catalog 3 active tiqits −$1.35"
  end

  test "a credit that only applies to the catalog says so" do
    text = grid_text(group: {"0", 0}, catalog: {"1.35", 3})

    assert text =~ "Entire catalog 3 active tiqits −$1.35"
    refute text =~ "Entire series 0"
  end

  test "nothing shows without credit, or on the gift grid" do
    refute grid_text(group: {"0", 0}, catalog: {"0", 0}) =~ "Tiqit Up credit"

    refute grid_text(group: {"0.90", 2}, catalog: {"0.90", 2}, apply_tiqit_up?: false) =~
             "Tiqit Up credit"
  end

  test "the content card title stops at three lines" do
    html =
      render_component(&GiftModalComponents.content_shelf/1,
        image_url: "/x.png",
        title: "A long title"
      )

    assert html |> Floki.parse_fragment!() |> Floki.find("h3.line-clamp-3") |> Floki.text() =~
             "A long title"
  end

  defp grid_text(opts) do
    {group_credit, group_count} = opts[:group]
    {catalog_credit, catalog_count} = Keyword.get(opts, :catalog, {"0", 0})

    catalog = %Catalog{
      type: :catalog,
      group_type: :series,
      piece_type: :episode,
      tiqit_classes: Keyword.get(opts, :catalog_classes, [class(3, "5.00")])
    }

    render_component(&Components.tiqit_class_grid/1,
      balance: Decimal.new("20.00"),
      piece: %ContentPiece{tiqit_classes: [class(1, "0.45")]},
      group: %ContentGroup{catalog: catalog, tiqit_classes: [class(2, "2.00")]},
      tiqit_up_group_credit: Decimal.new(group_credit),
      tiqit_up_group_count: group_count,
      tiqit_up_catalog_credit: Decimal.new(catalog_credit),
      tiqit_up_catalog_count: catalog_count,
      apply_tiqit_up?: Keyword.get(opts, :apply_tiqit_up?, true)
    )
    |> Floki.parse_fragment!()
    |> Floki.text(sep: " ")
    |> String.split()
    |> Enum.join(" ")
  end

  defp class(id, price), do: %TiqitClass{id: id, duration_hours: 24, price: Decimal.new(price)}
end
