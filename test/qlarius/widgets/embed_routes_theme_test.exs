defmodule QlariusWeb.Widgets.EmbedRoutesThemeTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Creators
  alias Qlarius.Repo
  alias Qlarius.Sponster.Recipients
  alias Qlarius.Tiqit.Arcade.{Catalog, ContentGroup, ContentPiece}

  setup do
    {:ok, creator} =
      Creators.create_creator(%{"name" => "Theme routes #{System.unique_integer([:positive])}"})

    {:ok, %{user: owner}} =
      Accounts.register_new_user(%{
        alias: "theme-routes-owner-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    {:ok, recipient} =
      Recipients.create_recipient(%{
        "user_id" => owner.id,
        "name" => creator.name,
        "site_url" => "https://theme.example",
        "recipient_type_id" => 1,
        "split_code" => Ecto.UUID.generate(),
        "target_amount" => "0.00",
        "creator_id" => creator.id,
        "is_primary" => true
      })

    catalog =
      %Catalog{creator_id: creator.id}
      |> Catalog.changeset(%{
        "name" => "Routes#{System.unique_integer([:positive])}",
        "url" => "https://theme.example/#{System.unique_integer([:positive])}",
        "type" => "catalog",
        "group_type" => "section",
        "piece_type" => "article"
      })
      |> Repo.insert!()

    group =
      %ContentGroup{catalog_id: catalog.id}
      |> ContentGroup.changeset(%{"title" => "Theme group"})
      |> Repo.insert!()

    piece =
      %ContentPiece{content_group_id: group.id}
      |> ContentPiece.changeset(%{"title" => "Theme piece", "date_published" => ~D[2026-01-01]})
      |> Repo.insert!()

    %{creator: creator, recipient: recipient, catalog: catalog, group: group, piece: piece}
  end

  test "ads drawer, tip jar, and arqade widget routes pin creator theme (light/dark) and system uses widget-system",
       %{creator: creator, recipient: recipient, catalog: catalog, group: group, piece: piece} do
    {:ok, creator} =
      Creators.update_creator(creator, %{
        "ad_strip_theme" => "dark",
        "tip_jar_theme" => "light",
        "arqade_theme" => "dark"
      })

    ads = get(build_conn(), "/widgets/ads_ext/#{recipient.split_code}")
    assert html_response(ads, 200) =~ ~s(data-theme="dark")
    assert html_response(ads, 200) =~ ~s(data-theme-mode="widget")

    tip = get(build_conn(), "/widgets/insta_tip?split_code=#{recipient.split_code}")
    assert html_response(tip, 200) =~ ~s(data-theme="light")
    assert html_response(tip, 200) =~ ~s(data-theme-mode="widget")

    creator_page = get(build_conn(), "/widgets/arqade/creator/#{creator.id}")
    assert html_response(creator_page, 200) =~ ~s(data-theme="dark")
    assert html_response(creator_page, 200) =~ ~s(data-theme-mode="widget")

    catalog_page = get(build_conn(), "/widgets/arqade/catalog/#{catalog.id}")
    assert html_response(catalog_page, 200) =~ ~s(data-theme="dark")
    assert html_response(catalog_page, 200) =~ ~s(data-theme-mode="widget")

    group_page = get(build_conn(), "/widgets/arqade/group/#{group.id}")
    assert html_response(group_page, 200) =~ ~s(data-theme="dark")
    assert html_response(group_page, 200) =~ ~s(data-theme-mode="widget")

    piece_page = get(build_conn(), "/widgets/arqade/#{piece.id}")
    assert html_response(piece_page, 200) =~ ~s(data-theme="dark")
    assert html_response(piece_page, 200) =~ ~s(data-theme-mode="widget")

    {:ok, _creator} =
      Creators.update_creator(creator, %{
        "ad_strip_theme" => "system",
        "tip_jar_theme" => "system",
        "arqade_theme" => "system"
      })

    ads_system = get(build_conn(), "/widgets/ads_ext/#{recipient.split_code}")
    html = html_response(ads_system, 200)
    assert html =~ ~s(data-theme-mode="widget-system")
    refute html =~ ~s(data-theme="light")
    refute html =~ ~s(data-theme="dark")

    tip_system = get(build_conn(), "/widgets/insta_tip?split_code=#{recipient.split_code}")
    html = html_response(tip_system, 200)
    assert html =~ ~s(data-theme-mode="widget-system")
    refute html =~ ~s(data-theme="light")
    refute html =~ ~s(data-theme="dark")

    catalog_system = get(build_conn(), "/widgets/arqade/catalog/#{catalog.id}")
    html = html_response(catalog_system, 200)
    assert html =~ ~s(data-theme-mode="widget-system")
    refute html =~ ~s(data-theme="light")
    refute html =~ ~s(data-theme="dark")
  end

  test "explicit force_theme wins on embed routes", %{creator: creator, recipient: recipient} do
    {:ok, _creator} = Creators.update_creator(creator, %{"ad_strip_theme" => "dark"})

    forced =
      get(build_conn(), "/widgets/ads_ext/#{recipient.split_code}?force_theme=light")

    forced_html = html_response(forced, 200)
    assert forced_html =~ ~s(data-theme="light")
    refute forced_html =~ ~s(data-theme="dark")
  end

  test "widget pages declare the color scheme their host iframe has to match", %{
    creator: creator,
    recipient: recipient
  } do
    path = "/widgets/ads_ext/#{recipient.split_code}"

    system = build_conn() |> get(path) |> html_response(200)
    assert color_scheme_meta(system) == "light dark"
    assert system =~ "qadabra_widget_color_scheme"

    {:ok, _creator} = Creators.update_creator(creator, %{"ad_strip_theme" => "light"})

    pinned = build_conn() |> get(path) |> html_response(200)
    assert color_scheme_meta(pinned) == "light"

    forced = build_conn() |> get(path <> "?force_theme=dark") |> html_response(200)
    assert color_scheme_meta(forced) == "dark"
  end

  test "every embed script gives its iframe a color scheme and follows the widget's" do
    for script <- ~w(
          sponster-tipjar-widget-ext-script.js
          tiqit-arqade-widget-script.js
          tiqit-pass-widget-script.js
          demosite/local_news/sponster-prod.js
          demosite/local_news/sponster-local.js
        ) do
      source = :qlarius |> Application.app_dir("priv/static/#{script}") |> File.read!()

      assert source =~ "light dark", "#{script} sets no default color-scheme"
      assert source =~ "qadabra_widget_color_scheme", "#{script} ignores the widget's scheme"
      refute source =~ "color-scheme: normal"
    end
  end

  test "the single piece page reports its content, not the frame that fills the iframe", %{
    piece: piece
  } do
    path = "/widgets/arqade/#{piece.id}"
    assert build_conn() |> get(path) |> html_response(200) =~ "data-widget-loading"

    {:ok, view, _html} = live(build_conn(), path)
    refute has_element?(view, "[data-widget-loading]")
    assert has_element?(view, ".arqade-single[data-widget-content]")
    refute has_element?(view, ".arqade-single-frame[data-widget-content]")
  end

  test "list pages, which scroll inside the iframe, declare a fixed height", %{
    creator: creator,
    catalog: catalog,
    group: group
  } do
    for path <- [
          "/widgets/arqade",
          "/widgets/arqade/creator/#{creator.id}",
          "/widgets/arqade/catalog/#{catalog.id}",
          "/widgets/arqade/group/#{group.id}"
        ] do
      html = build_conn() |> get(path) |> html_response(200)
      assert html =~ ~s(data-widget-height="720"), "#{path} declares no height"
    end
  end

  test "the arqade embed script fits its iframe to the reported height" do
    source =
      :qlarius
      |> Application.app_dir("priv/static/tiqit-arqade-widget-script.js")
      |> File.read!()

    assert source =~ "qadabra_widget_height"
    assert source =~ "purchaseIframe.style.height = '720px'"
    assert source =~ "timerIframe.style.height = '80px'"
  end

  defp color_scheme_meta(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(~s(meta[name="color-scheme"]))
    |> LazyHTML.attribute("content")
    |> List.first()
  end

  test "non creator-scoped widget routes default to widget-system (but allow force_theme)",
       _context do
    discovery = get(build_conn(), "/widgets/arqade")
    html = html_response(discovery, 200)
    assert html =~ ~s(data-theme-mode="widget-system")
    refute html =~ ~s(data-theme="light")
    refute html =~ ~s(data-theme="dark")

    discovery_forced = get(build_conn(), "/widgets/arqade?force_theme=light")
    forced_html = html_response(discovery_forced, 200)
    assert forced_html =~ ~s(data-theme="light")
    assert forced_html =~ ~s(data-theme-mode="widget")

    wallet = get(build_conn(), "/widgets/wallet")
    wallet_html = html_response(wallet, 200)
    assert wallet_html =~ ~s(data-theme-mode="widget-system")
    refute wallet_html =~ ~s(data-theme="light")
    refute wallet_html =~ ~s(data-theme="dark")
  end
end
