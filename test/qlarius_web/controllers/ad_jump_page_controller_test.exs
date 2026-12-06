defmodule QlariusWeb.AdJumpPageControllerTest do
  use QlariusWeb.ConnCase

  alias Qlarius.Accounts
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Sponster.Offer
  alias Qlarius.Wallets
  alias Qlarius.Wallets.LedgerHeader

  alias Qlarius.Sponster.Campaigns.{
    Campaign,
    MediaRun,
    MediaSequence,
    Target,
    TargetBand
  }

  alias Qlarius.Sponster.Ads.{MediaPiecePhase, MediaPieceType}

  import Ecto.Query

  setup %{conn: conn} do
    {:ok, %{user: user, me_file: me_file}} =
      Accounts.register_new_user(%{
        alias: "test-user-#{System.unique_integer([:positive])}"
      })

    ensure_three_tap_phases!()
    ensure_sponster_ledger_header!()

    %{conn: log_in_user(conn, user), user: user, me_file: me_file}
  end

  describe "GET /jump/:id (exit hatch)" do
    test "renders a Back to app link using return_to when provided", %{conn: conn} do
      offer = offer_fixture()
      conn = %{conn | host: "qadabra.app"}

      return_to = "/ads?tab=three_tap"
      conn = get(conn, ~p"/jump/#{offer.id}?#{%{return_to: return_to}}")
      html = html_response(conn, 200)

      assert html =~ ~s(id="ad-jump-exit")
      assert html =~ ~s(href="#{return_to}")
      assert html =~ ~s(data-exit-to-app)
      assert html =~ "window.opener"
    end

    test "falls back to /ads on qadabra hosts when origin is missing", %{conn: conn} do
      offer = offer_fixture()
      conn = %{conn | host: "qadabra.app"}

      conn = get(conn, ~p"/jump/#{offer.id}")
      html = html_response(conn, 200)

      assert html =~ ~s(id="ad-jump-exit")
      assert html =~ ~s(href="/ads")
    end
  end

  describe "POST /jump/collect" do
    test "rejects a collect for an offer that belongs to another MeFile", %{
      conn: conn,
      me_file: _me_file
    } do
      offer = offer_fixture()
      campaign_header = Repo.get_by!(LedgerHeader, campaign_id: offer.campaign_id)
      balance_before = campaign_header.balance

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/jump/collect", %{offer_id: offer.id})

      assert json_response(conn, 403) == %{"error" => "Offer not available"}
      refute Repo.exists?(from a in AdEvent, where: a.offer_id == ^offer.id)
      assert Decimal.eq?(Repo.reload!(campaign_header).balance, balance_before)
    end

    test "collects once for the signed-in owner's offer and ignores a replay", %{
      conn: conn,
      user: user,
      me_file: me_file
    } do
      offer = offer_fixture(me_file_id: me_file.id)

      conn1 =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/jump/collect", %{offer_id: offer.id, autosplit: "0"})

      assert %{"success" => true, "jump_url" => jump_url} = json_response(conn1, 200)
      assert is_binary(jump_url)

      conn2 =
        build_conn()
        |> log_in_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/jump/collect", %{offer_id: offer.id, autosplit: "0"})

      assert %{"success" => true} = json_response(conn2, 200)
      assert Repo.aggregate(from(a in AdEvent, where: a.offer_id == ^offer.id), :count) == 1

      campaign_header = Repo.get_by!(LedgerHeader, campaign_id: offer.campaign_id)
      event = Repo.one!(from a in AdEvent, where: a.offer_id == ^offer.id)
      assert Decimal.eq?(campaign_header.balance, Decimal.negate(event.event_marketer_cost_amt))
    end
  end

  defp offer_fixture(opts \\ []) do
    category = Qlarius.AdCategoryFixtures.row_fixture()
    media_piece = Qlarius.AdCategoryFixtures.media_piece_fixture(category)
    marketer_id = media_piece.marketer_id

    target =
      %Target{}
      |> Target.changeset(%{
        title: "Target #{System.unique_integer([:positive])}",
        marketer_id: marketer_id
      })
      |> Repo.insert!()

    target_band =
      %TargetBand{}
      |> TargetBand.changeset(%{target_id: target.id, is_bullseye: "1"})
      |> Repo.insert!()

    media_sequence =
      %MediaSequence{}
      |> MediaSequence.changeset(%{
        title: "Media sequence #{System.unique_integer([:positive])}",
        marketer_id: marketer_id
      })
      |> Repo.insert!()

    campaign =
      %Campaign{}
      |> Campaign.changeset(%{
        title: "Campaign #{System.unique_integer([:positive])}",
        marketer_id: marketer_id,
        target_id: target.id,
        media_sequence_id: media_sequence.id,
        start_date: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second),
        is_payable: true
      })
      |> Repo.insert!()

    insert_ledger_header!(%{
      description: "Campaign: #{campaign.title}",
      balance: Decimal.new("0.00"),
      balance_payable: Decimal.new("0.00"),
      campaign_id: campaign.id,
      marketer_id: marketer_id
    })

    media_run =
      %MediaRun{}
      |> MediaRun.changeset(%{
        marketer_id: marketer_id,
        media_piece_id: media_piece.id,
        media_sequence_id: media_sequence.id
      })
      |> Repo.insert!()

    me_file_id =
      Keyword.get_lazy(opts, :me_file_id, fn ->
        Qlarius.TargetingFixtures.me_file_fixture().id
      end)

    unless Repo.get_by(LedgerHeader, me_file_id: me_file_id) do
      insert_ledger_header!(%{
        description: "MeFile #{me_file_id}",
        balance: Decimal.new("0.00"),
        balance_payable: Decimal.new("0.00"),
        me_file_id: me_file_id
      })
    end

    %Offer{}
    |> Offer.changeset(%{
      campaign_id: campaign.id,
      me_file_id: me_file_id,
      media_run_id: media_run.id,
      media_piece_id: media_piece.id,
      target_band_id: target_band.id,
      offer_amt: Decimal.new("1.00"),
      marketer_cost_amt: Decimal.new("1.00"),
      ad_phase_count_to_complete: 2,
      matching_tags_snapshot: %{},
      is_payable: true,
      is_current: true
    })
    |> Repo.insert!()
  end

  defp ensure_three_tap_phases! do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    unless Repo.get(MediaPieceType, 1) do
      Repo.insert!(%MediaPieceType{
        id: 1,
        name: "three_tap",
        desc: "3-tap",
        ad_phase_count_to_complete: 2,
        base_fee: Decimal.new("0.10"),
        markup_multiplier: Decimal.new("1.5"),
        created_at: now
      })
    end

    unless Repo.get_by(MediaPiecePhase, media_piece_type_id: 1, phase: 1) do
      Repo.insert!(%MediaPiecePhase{
        media_piece_type_id: 1,
        phase: 1,
        name: "Banner",
        desc: "Banner",
        is_final_phase: false,
        pay_to_me_file_fixed: Decimal.new("0.05"),
        pay_to_sponster_fixed: Decimal.new("0.01"),
        created_at: now
      })
    end

    unless Repo.get_by(MediaPiecePhase, media_piece_type_id: 1, phase: 2) do
      Repo.insert!(%MediaPiecePhase{
        media_piece_type_id: 1,
        phase: 2,
        name: "Jump",
        desc: "Jump",
        is_final_phase: true,
        pay_to_me_file_fixed: Decimal.new("0.00"),
        pay_to_sponster_fixed: Decimal.new("0.00"),
        created_at: now
      })
    end
  end

  defp ensure_sponster_ledger_header! do
    id = Wallets.sponster_ledger_header_id()

    unless Repo.get(LedgerHeader, id) do
      Repo.insert!(%LedgerHeader{
        id: id,
        description: "SPONSTER",
        balance: Decimal.new("0.00"),
        balance_payable: Decimal.new("0.00")
      })
    end
  end

  defp insert_ledger_header!(attrs) do
    id = 1_000_000_000 + System.unique_integer([:positive])
    Repo.insert!(struct(LedgerHeader, Map.put(Map.new(attrs), :id, id)))
  end
end
