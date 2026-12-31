defmodule QlariusWeb.QlinkPageArqadeHeightTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.Creators
  alias Qlarius.Qlink
  alias Qlarius.Qlink.QlinkLink
  alias Qlarius.Repo
  alias Qlarius.Tiqit.Arcade.{Catalog, ContentGroup, ContentPiece}

  setup %{conn: conn} do
    unique = System.unique_integer([:positive])
    {:ok, creator} = Creators.create_creator(%{"name" => "Heights #{unique}"})

    catalog =
      %Catalog{creator_id: creator.id}
      |> Catalog.changeset(%{
        "name" => "Heights#{unique}",
        "url" => "https://heights.example/#{unique}",
        "type" => "catalog",
        "group_type" => "section",
        "piece_type" => "article"
      })
      |> Repo.insert!()

    group =
      %ContentGroup{catalog_id: catalog.id}
      |> ContentGroup.changeset(%{"title" => "Heights group"})
      |> Repo.insert!()

    piece =
      %ContentPiece{content_group_id: group.id}
      |> ContentPiece.changeset(%{"title" => "Heights piece", "date_published" => ~D[2026-01-01]})
      |> Repo.insert!()

    {:ok, page} =
      Qlink.create_page(%{
        "alias" => "heights#{unique}",
        "slug" => "heights#{unique}",
        "title" => "Heights page",
        "creator_id" => creator.id,
        "is_published" => true
      })

    %{conn: %{conn | host: "localhost"}, page: page, catalog: catalog, piece: piece}
  end

  test "an inline arqade block takes its height as a maximum", ctx do
    html = render_page_with_embed(ctx, "/widgets/arqade/#{ctx.piece.id}", 640)

    assert html =~ "qlink-arqade-embed-cage"
    assert html =~ ~s(style="max-height: 640px;")
  end

  test "an iframe block keeps its height, since it can't follow its content", ctx do
    html = render_page_with_embed(ctx, "/widgets/arqade/catalog/#{ctx.catalog.id}", 640)

    refute html =~ "qlink-arqade-embed-cage"
    assert html =~ ~s(style="height: 640px; max-height: 640px;")
  end

  defp render_page_with_embed(%{conn: conn, page: page}, path, height) do
    url = "https://qadabra.app" <> path

    Repo.insert!(%QlinkLink{
      qlink_page_id: page.id,
      type: :embed,
      title: "Embed",
      url: url,
      display_order: 1,
      is_visible: true,
      embed_config: %{"platform" => "iframe", "url" => url, "height" => height}
    })

    {:ok, _view, html} = live(conn, "/@#{page.alias}")
    html
  end
end
