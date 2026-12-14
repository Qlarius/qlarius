defmodule QlariusWeb.SurfaceResumeLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Accounts.Scope
  alias Qlarius.Accounts.SignupIntent
  alias Qlarius.Accounts.SurfaceDraft
  alias Qlarius.AdCategoryFixtures
  alias Qlarius.ContentSharing
  alias Qlarius.Creators
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.{Campaign, MediaRun, MediaSequence, Target, TargetBand}
  alias Qlarius.Sponster.Offer
  alias Qlarius.Sponster.Recipient
  alias Qlarius.Tiqit.Arcade.{Catalog, ContentGroup, ContentPiece}
  alias Qlarius.Wallets.LedgerEvent

  test "a saved tip reopens the confirmation and does not create a request", %{conn: conn} do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "tip-resume-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    recipient =
      %Recipient{}
      |> Recipient.changeset(%{
        user_id: user.id,
        name: "Resume Recipient",
        site_url: "https://example.com",
        recipient_type_id: 1,
        split_code: Ecto.UUID.generate()
      })
      |> Repo.insert!()

    conn =
      conn
      |> log_in_user(user)
      |> put_session(:qadabra_resume, SurfaceDraft.stash_resume("tip:#{recipient.id}:1.00"))

    {:ok, _view, html} = live(conn, "/widgets/insta_tip?split_code=#{recipient.split_code}")

    assert html =~ "Confirm tip"
    assert html =~ "Open available ads"
    refute html =~ "InstaTip sent"

    refute Repo.exists?(from e in LedgerEvent, where: e.requested_by_user_id == ^user.id)

    # Refreshing with the same session cookie must not re-open Confirm tip.
    {:ok, _refreshed_view, refreshed_html} =
      live(conn, "/widgets/insta_tip?split_code=#{recipient.split_code}")

    refute refreshed_html =~ "Confirm tip"
  end

  test "a saved ad drawer with no ads stays on the publisher page", %{conn: conn} do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "drawer-resume-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    {:ok, %{user: creator}} =
      Accounts.register_new_user(%{
        alias: "drawer-creator-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    recipient =
      %Recipient{}
      |> Recipient.changeset(%{
        user_id: creator.id,
        name: "Drawer Recipient",
        site_url: "https://example.com",
        recipient_type_id: 1,
        split_code: Ecto.UUID.generate()
      })
      |> Repo.insert!()

    conn =
      conn
      |> log_in_user(user)
      |> put_session(:qadabra_resume, SurfaceDraft.stash_resume("drawer:#{recipient.id}"))

    {:ok, view, _html} = live(conn, "/widgets/ads_ext/#{recipient.split_code}")
    html = wait_for(view, "No ads are ready")

    assert html =~ "No ads are ready"
    refute html =~ "Confirm tip"
  end

  test "a saved ad drawer with live offers reopens once and does not reopen on refresh", %{
    conn: conn
  } do
    {:ok, %{user: user, me_file: me_file}} =
      Accounts.register_new_user(%{
        alias: "offers-drawer-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    {:ok, %{user: creator}} =
      Accounts.register_new_user(%{
        alias: "offers-creator-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    recipient =
      %Recipient{}
      |> Recipient.changeset(%{
        user_id: creator.id,
        name: "Offers Recipient",
        site_url: "https://example.com",
        recipient_type_id: 1,
        split_code: Ecto.UUID.generate()
      })
      |> Repo.insert!()

    insert_live_offer!(me_file, "1.25")

    conn =
      conn
      |> log_in_user(user)
      |> put_session(:qadabra_resume, SurfaceDraft.stash_resume("drawer:#{recipient.id}"))

    {:ok, view, _html} = live(conn, "/widgets/ads_ext/#{recipient.split_code}")

    assert wait_assign(view, :show_sponster_drawer, true)
    refute :sys.get_state(view.pid).socket.assigns[:video_payment_collected]
    html = render(view)
    refute html =~ "No ads are ready"
    refute html =~ "Confirm tip"

    # Refreshing the page with the same session cookie must keep the drawer closed.
    {:ok, refreshed_view, _html} = live(conn, "/widgets/ads_ext/#{recipient.split_code}")
    assert wait_assign(refreshed_view, :offers_loaded?, true)
    refute :sys.get_state(refreshed_view.pid).socket.assigns[:show_sponster_drawer]
  end

  test "a stale unticketed qadabra_resume cookie does not auto-open the ad drawer", %{conn: conn} do
    {:ok, %{user: user, me_file: me_file}} =
      Accounts.register_new_user(%{
        alias: "stale-drawer-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    {:ok, %{user: creator}} =
      Accounts.register_new_user(%{
        alias: "stale-creator-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    recipient =
      %Recipient{}
      |> Recipient.changeset(%{
        user_id: creator.id,
        name: "Stale Recipient",
        site_url: "https://example.com",
        recipient_type_id: 1,
        split_code: Ecto.UUID.generate()
      })
      |> Repo.insert!()

    insert_live_offer!(me_file, "1.25")

    conn =
      conn
      |> log_in_user(user)
      |> put_session(:qadabra_resume, "drawer:#{recipient.id}")

    {:ok, view, _html} = live(conn, "/widgets/ads_ext/#{recipient.split_code}")
    assert wait_assign(view, :offers_loaded?, true)
    refute :sys.get_state(view.pid).socket.assigns[:show_sponster_drawer]
  end

  test "a share link opens granted access without payment and keeps an unrelated brand out", %{
    conn: conn
  } do
    {:ok, %{user: sender}} =
      Accounts.register_new_user(%{
        alias: "share-sender-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    {:ok, creator} =
      Creators.create_creator(%{"name" => "Share Creator #{System.unique_integer([:positive])}"})

    catalog =
      %Catalog{creator_id: creator.id}
      |> Catalog.changeset(%{
        name: "Share Cat",
        url: "https://example.com/#{System.unique_integer([:positive])}",
        type: :catalog,
        group_type: :show,
        piece_type: :episode
      })
      |> Repo.insert!()

    group =
      %ContentGroup{catalog_id: catalog.id}
      |> ContentGroup.changeset(%{title: "Share Group"})
      |> Repo.insert!()

    piece =
      %ContentPiece{content_group_id: group.id}
      |> ContentPiece.changeset(%{title: "Share Piece", date_published: ~D[2025-01-01]})
      |> Repo.insert!()

    {:ok, %{raw_token: token, claim_path: path}} =
      ContentSharing.create_share(Scope.for_user(sender), %{
        content_piece_id: piece.id,
        content_group_id: group.id
      })

    assert SurfaceDraft.invitation_step(:active_share).payment? == false
    assert SurfaceDraft.invitation_step(:active_share).step == :show_access

    intent = %{"return_to" => path, "brand" => "sponster"}
    assert SignupIntent.destination(intent, account: :new, ads_available: true) == path

    assert {:error, {:redirect, %{to: forked}}} = live(conn, path)
    assert String.starts_with?(forked, "/tiqit/share/")
    refute forked == path

    {:ok, _view, html} = live(conn, forked)
    assert html =~ "Share Piece" or html =~ "Share Group" or html =~ "Tiqit"
    refute html =~ "Confirm tip"
    assert {:ok, resolved} = ContentSharing.get_invitation_by_token(token)
    assert resolved.state == :active_share
    assert SurfaceDraft.decode(SurfaceDraft.encode(:share, token)) == {:share, token}
  end

  test "utm_brand is stored from the inbound query", %{conn: conn} do
    conn = get(conn, "/connect?utm_brand=qlink&return_to=/tiqit/share/local-token")
    intent = get_session(conn, SignupIntent.session_key())

    assert intent["brand"] == "qlink"
    assert intent["return_to"] == "/tiqit/share/local-token"

    assert SignupIntent.destination(intent, account: :new, ads_available: true) ==
             "/tiqit/share/local-token"
  end

  defp wait_for(view, text, tries \\ 20) do
    html = render(view)

    if html =~ text or tries == 0 do
      html
    else
      Process.sleep(25)
      wait_for(view, text, tries - 1)
    end
  end

  defp wait_assign(view, key, expected, tries \\ 40) do
    value = :sys.get_state(view.pid).socket.assigns[key]

    cond do
      value == expected ->
        value

      tries == 0 ->
        flunk("assign #{inspect(key)} stayed #{inspect(value)}, wanted #{inspect(expected)}")

      true ->
        Process.sleep(25)
        wait_assign(view, key, expected, tries - 1)
    end
  end

  defp insert_live_offer!(me_file, amount) do
    marketer = AdCategoryFixtures.marketer_fixture()
    piece = AdCategoryFixtures.media_piece_fixture(AdCategoryFixtures.row_fixture(), marketer)

    sequence =
      %MediaSequence{}
      |> MediaSequence.changeset(%{title: "Seq", marketer_id: marketer.id})
      |> Repo.insert!()

    media_run =
      %MediaRun{}
      |> MediaRun.changeset(%{
        marketer_id: marketer.id,
        media_piece_id: piece.id,
        media_sequence_id: sequence.id,
        frequency: 2,
        frequency_buffer_hours: 24,
        maximum_banner_count: 3,
        banner_retry_buffer_hours: 10,
        is_active: true,
        sequence_start_phase: 1,
        sequence_end_phase: 2
      })
      |> Repo.insert!()

    target =
      %Target{}
      |> Target.changeset(%{title: "Target", marketer_id: marketer.id})
      |> Repo.insert!()

    band =
      %TargetBand{}
      |> TargetBand.changeset(%{target_id: target.id, is_bullseye: "1"})
      |> Repo.insert!()

    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    campaign =
      %Campaign{}
      |> Campaign.changeset(%{
        marketer_id: marketer.id,
        title: "Campaign #{System.unique_integer([:positive])}",
        target_id: target.id,
        media_sequence_id: sequence.id,
        start_date: NaiveDateTime.add(now, -72, :hour)
      })
      |> Ecto.Changeset.change(launched_at: NaiveDateTime.add(now, -48, :hour))
      |> Repo.insert!()

    %Offer{}
    |> Offer.changeset(%{
      campaign_id: campaign.id,
      me_file_id: me_file.id,
      media_run_id: media_run.id,
      media_piece_id: piece.id,
      target_band_id: band.id,
      offer_amt: Decimal.new(amount),
      marketer_cost_amt: Decimal.new("2.00"),
      is_payable: true,
      is_throttled: false,
      is_current: true,
      is_jobbed: false,
      matching_tags_snapshot: %{},
      ad_phase_count_to_complete: 2
    })
    |> Repo.insert!()
  end
end
