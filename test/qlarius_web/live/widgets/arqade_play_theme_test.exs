defmodule QlariusWeb.Widgets.ArqadePlayThemeTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Accounts.Scope
  alias Qlarius.Creators
  alias Qlarius.Repo
  alias Qlarius.Tiqit.Arcade.{Catalog, ContentGroup, ContentPiece, Tiqit, TiqitClass}

  @sync_id "7d1c2b3a-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
  @host_url "https://publisher.example/story"

  setup %{conn: conn} do
    {:ok, creator} =
      Creators.create_creator(%{"name" => "Play theme #{System.unique_integer([:positive])}"})

    catalog =
      %Catalog{creator_id: creator.id}
      |> Catalog.changeset(%{
        "name" => "Play#{System.unique_integer([:positive])}",
        "url" => "https://play.example/#{System.unique_integer([:positive])}",
        "type" => "catalog",
        "group_type" => "show",
        "piece_type" => "episode"
      })
      |> Repo.insert!()

    group =
      %ContentGroup{catalog_id: catalog.id}
      |> ContentGroup.changeset(%{"title" => "Play group"})
      |> Repo.insert!()

    piece =
      %ContentPiece{content_group_id: group.id}
      |> ContentPiece.changeset(%{"title" => "Play piece", "date_published" => ~D[2026-01-01]})
      |> Repo.insert!()

    %TiqitClass{content_piece_id: piece.id}
    |> TiqitClass.changeset(%{duration_hours: 3, price: Decimal.new("0.10")})
    |> Repo.insert!()

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "play-theme-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    user = Repo.preload(user, :me_file)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    %Tiqit{}
    |> Tiqit.changeset(%{
      purchased_at: now,
      expires_at: DateTime.add(now, 2, :hour),
      me_file_id: user.me_file.id,
      content_piece_id: piece.id,
      price: Decimal.new("0.00"),
      duration_hours: 3
    })
    |> Repo.insert!()

    %{
      conn: log_in_user(conn, user),
      creator: creator,
      group: group,
      piece: piece,
      scope: Scope.for_user(user)
    }
  end

  test "list, play, and back keep an explicit force_theme plus the embed params", %{
    conn: conn,
    creator: creator,
    group: group,
    piece: piece
  } do
    {:ok, _} = Creators.update_creator(creator, %{"arqade_theme" => "dark"})

    list_path =
      "/widgets/arqade/group/#{group.id}?content_id=#{piece.id}&force_theme=light&host_url=#{URI.encode_www_form(@host_url)}&sync_id=#{@sync_id}"

    list = get(conn, list_path)
    assert html_response(list, 200) =~ ~s(data-theme="light")
    assert html_response(list, 200) =~ ~s(data-theme-mode="widget")

    {:ok, view, _html} = live(conn, list_path)
    play_path = click_play(view)

    assert play_path =~ "/widgets/content/#{piece.id}"
    play_query = play_path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert play_query["force_theme"] == "light"
    assert play_query["host_url"] == @host_url
    assert play_query["sync_id"] == @sync_id

    play = get(conn, play_path)
    play_html = html_response(play, 200)
    assert play_html =~ ~s(data-theme="light")
    assert play_html =~ ~s(data-theme-mode="widget")
    assert play_html =~ "To full Episode arqade"
    refute play_html =~ ~s(data-theme="dark")

    back = back_path(play_html, group.id)
    back_query = back |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert back_query["content_id"] == to_string(piece.id)
    assert back_query["force_theme"] == "light"
    assert back_query["host_url"] == @host_url
    assert back_query["sync_id"] == @sync_id

    back_html = html_response(get(conn, back), 200)
    assert back_html =~ ~s(data-theme="light")
    refute back_html =~ ~s(data-theme="dark")
  end

  test "group system with a creator light theme stays light from the list through play and back", %{
    conn: conn,
    creator: creator,
    group: group,
    piece: piece
  } do
    {:ok, _} = Creators.update_creator(creator, %{"arqade_theme" => "light"})

    {:ok, group} =
      group
      |> ContentGroup.changeset(%{"arqade_theme" => "system"})
      |> Repo.update()

    list_path = "/widgets/arqade/group/#{group.id}?content_id=#{piece.id}"
    list_html = html_response(get(conn, list_path), 200)
    assert list_html =~ ~s(data-theme="light")
    assert list_html =~ ~s(data-theme-mode="widget")

    {:ok, view, _html} = live(conn, list_path)
    play_path = click_play(view)
    assert play_path == "/widgets/content/#{piece.id}"

    play_html = html_response(get(conn, play_path), 200)
    assert play_html =~ ~s(data-theme="light")
    assert play_html =~ ~s(data-theme-mode="widget")

    back = back_path(play_html, group.id)
    refute String.contains?(back, "force_theme")

    back_html = html_response(get(conn, back), 200)
    assert back_html =~ ~s(data-theme="light")
    assert back_html =~ ~s(data-theme-mode="widget")
  end

  test "group system with a creator system theme follows the reader on list and play", %{
    conn: conn,
    creator: creator,
    group: group,
    piece: piece
  } do
    {:ok, _} = Creators.update_creator(creator, %{"arqade_theme" => "system"})

    {:ok, _} =
      group
      |> ContentGroup.changeset(%{"arqade_theme" => "system"})
      |> Repo.update()

    assert_widget_system(conn, "/widgets/arqade/group/#{group.id}")
    assert_widget_system(conn, "/widgets/content/#{piece.id}")
  end

  test "an explicit group dark theme overrides a light creator on list and play", %{
    conn: conn,
    creator: creator,
    group: group,
    piece: piece
  } do
    {:ok, _} = Creators.update_creator(creator, %{"arqade_theme" => "light"})

    {:ok, _} =
      group
      |> ContentGroup.changeset(%{"arqade_theme" => "dark"})
      |> Repo.update()

    for path <- ["/widgets/arqade/group/#{group.id}", "/widgets/content/#{piece.id}"] do
      html = html_response(get(conn, path), 200)
      assert html =~ ~s(data-theme="dark")
      assert html =~ ~s(data-theme-mode="widget")
      refute html =~ ~s(data-theme="light")
    end
  end

  test "the unlocked single piece shows the time left", %{conn: conn, piece: piece} do
    {:ok, view, _html} = live(conn, "/widgets/arqade/#{piece.id}")

    assert has_element?(view, ".tiqit-access-bar .tiqit-countdown", "left")
  end

  test "a lifetime tiqit unlocks every page, with no countdown", %{
    conn: conn,
    group: group,
    piece: piece,
    scope: scope
  } do
    Tiqit
    |> Repo.get_by!(me_file_id: scope.user.me_file.id, content_piece_id: piece.id)
    |> Ecto.Changeset.change(expires_at: nil)
    |> Repo.update!()

    {:ok, single, _html} = live(conn, "/widgets/arqade/#{piece.id}")
    assert has_element?(single, ".tiqit-access-bar .tiqit-countdown", "Lifetime access")

    {:ok, list, _html} = live(conn, "/widgets/arqade/group/#{group.id}?content_id=#{piece.id}")
    assert has_element?(list, ".tiqit-countdown", "Lifetime access")

    assert conn |> get("/widgets/content/#{piece.id}") |> html_response(200) =~ "Lifetime access"
  end

  defp assert_widget_system(conn, path) do
    html = html_response(get(conn, path), 200)
    assert html =~ ~s(data-theme-mode="widget-system")
    refute html =~ ~s(data-theme="light")
    refute html =~ ~s(data-theme="dark")
  end

  defp click_play(view) do
    assert {:error, {:live_redirect, %{to: path}}} =
             view |> element("button.btn-sponster-play") |> render_click()

    path
  end

  defp back_path(html, group_id) do
    [href] =
      Regex.run(
        ~r/href="([^"]*\/arqade\/group\/#{group_id}\?[^"]*)"/,
        html,
        capture: :all_but_first
      )

    String.replace(href, "&amp;", "&")
  end
end
