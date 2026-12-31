defmodule Qlarius.Qai.WalletToolsTest do
  use Qlarius.DataCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.AdCategoryFixtures
  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Tools
  alias Qlarius.Qai.WalletTools
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Sponster.Ads.AdCategory
  alias Qlarius.Sponster.Campaigns.{Campaign, MediaRun, MediaSequence, Target, TargetBand}
  alias Qlarius.Sponster.Offer
  alias Qlarius.Wallets.{LedgerEntry, LedgerHeader}
  alias Qlarius.YouData.Traits.Trait

  setup do
    sex_parent =
      Repo.get(Trait, 1) ||
        Repo.insert!(%Trait{
          id: 1,
          trait_name: "Sex",
          input_type: "text",
          display_order: 1,
          modified_by: 0,
          added_by: 0
        })

    age_parent =
      Repo.get(Trait, 93) ||
        Repo.insert!(%Trait{
          id: 93,
          trait_name: "Age",
          input_type: "text",
          display_order: 1,
          modified_by: 0,
          added_by: 0
        })

    male =
      Repo.insert!(%Trait{
        parent_trait_id: sex_parent.id,
        trait_name: "Male",
        input_type: "text",
        display_order: 1,
        modified_by: 0,
        added_by: 0
      })

    age =
      Repo.insert!(%Trait{
        parent_trait_id: age_parent.id,
        trait_name: "35",
        input_type: "text",
        display_order: 1,
        modified_by: 0,
        added_by: 0
      })

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "wallet-qai-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+1555010#{Enum.random(1000..9999)}",
        sex_trait_id: male.id,
        age_trait_id: age.id
      })

    me_file = Accounts.get_me_file_by_user_id(user.id)

    %{user: user, me_file: me_file, male: male, age: age}
  end

  defp insert_ad_fixture!(me_file, opts) do
    business_name = Keyword.get(opts, :business_name, "Acme Co")
    ad_title = Keyword.get(opts, :ad_title, "Great Deal")
    body_copy = Keyword.get(opts, :body_copy, "Save today")
    display_url = Keyword.get(opts, :display_url, "acme.example.com")
    ad_label = Keyword.get(opts, :ad_label, "General")
    category_name = Keyword.get(opts, :category_name, ad_label)
    amount = Keyword.get(opts, :amount, "0.50")

    marketer =
      AdCategoryFixtures.marketer_fixture()
      |> Ecto.Changeset.change(
        business_name: business_name,
        business_url: "https://#{display_url}"
      )
      |> Repo.update!()

    ad_cat =
      Repo.get_by(AdCategory, ad_label: ad_label) ||
        AdCategoryFixtures.row_fixture(%{ad_label: ad_label, category_name: category_name})

    piece =
      AdCategoryFixtures.media_piece_fixture(ad_cat, marketer)
      |> Ecto.Changeset.change(title: ad_title, body_copy: body_copy, display_url: display_url)
      |> Repo.update!()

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

    offer =
      %Offer{}
      |> Offer.changeset(%{
        campaign_id: campaign.id,
        me_file_id: me_file.id,
        media_run_id: media_run.id,
        media_piece_id: piece.id,
        target_band_id: band.id,
        offer_amt: Decimal.new(amount),
        marketer_cost_amt: Decimal.new("1.00"),
        is_current: Keyword.get(opts, :is_current, true),
        is_payable: true,
        is_throttled: false,
        is_demo: false,
        ad_phase_count_to_complete: 2,
        matching_tags_snapshot: %{},
        pending_until: NaiveDateTime.add(now, 3600, :second)
      })
      |> Repo.insert!()

    %{
      marketer: marketer,
      piece: piece,
      campaign: campaign,
      media_run: media_run,
      band: band,
      offer: offer
    }
  end

  defp ensure_ledger_header!(me_file, balance, payable) do
    case Repo.get_by(LedgerHeader, me_file_id: me_file.id) do
      nil ->
        Repo.insert!(%LedgerHeader{
          me_file_id: me_file.id,
          description: "MeFile Wallet",
          balance: Decimal.new(balance),
          balance_payable: Decimal.new(payable)
        })

      header ->
        header
        |> Ecto.Changeset.change(
          balance: Decimal.new(balance),
          balance_payable: Decimal.new(payable)
        )
        |> Repo.update!()
    end
  end

  defp insert_ad_ledger_entry!(header, me_file, ad_fx, amt, created_at, desc) do
    ad_event =
      Repo.insert!(%AdEvent{
        offer_id: ad_fx.offer.id,
        me_file_id: me_file.id,
        campaign_id: ad_fx.campaign.id,
        media_run_id: ad_fx.media_run.id,
        media_piece_id: ad_fx.piece.id,
        media_piece_phase_id: 1,
        target_band_id: ad_fx.band.id,
        offer_bid_amt: Decimal.new(amt),
        is_throttled: false,
        is_offer_complete: true,
        ip_address: "127.0.0.1",
        url: "https://#{ad_fx.piece.display_url}",
        is_payable: true,
        offer_marketer_cost_amt: Decimal.new("1.00"),
        event_marketer_cost_amt: Decimal.new("1.00"),
        event_me_file_collect_amt: Decimal.new(amt),
        event_sponster_collect_amt: Decimal.new("0.10"),
        matching_tags_snapshot: %{}
      })

    entry =
      Repo.insert!(%LedgerEntry{
        ledger_header_id: header.id,
        ad_event_id: ad_event.id,
        amt: Decimal.new(amt),
        running_balance: header.balance,
        description: desc
      })

    from(e in LedgerEntry, where: e.id == ^entry.id)
    |> Repo.update_all(set: [created_at: created_at])

    entry
  end

  describe "get_wallet_summary" do
    test "returns balance breakdown and live Sponster ad offers for both Messages and Web surfaces",
         %{user: user, me_file: me_file} do
      ensure_ledger_header!(me_file, "12.45", "10.00")
      insert_ad_fixture!(me_file, amount: "1.25", is_current: true)
      insert_ad_fixture!(me_file, amount: "0.75", is_current: true)

      {msg_json, false} =
        WalletTools.handle("get_wallet_summary", me_file, user, %{}, surface: :messages)

      msg_data = Jason.decode!(msg_json)
      # available_to_spend = activity ($12.45) + default credit allowance ($2.00)
      assert msg_data["earned_balance"] == "$12.45"
      assert msg_data["available_to_spend"] == "$14.45"
      assert msg_data["credit_allowance"] == "$2.00"
      assert msg_data["cash_out_eligible"] == "$10.00"
      assert msg_data["wallet_url"] =~ ~r|^https?://[^/]+/go/wallet$|
      assert msg_data["available_ads"]["ad_count"] == 2
      assert msg_data["available_ads"]["total_value"] == "$2.00"
      assert msg_data["available_ads"]["ads_url"] =~ ~r|^https?://[^/]+/go/ads$|

      # Also works via Web Qai tool_handler
      {:ok, grant} = Qai.enable(me_file.id, user.id)
      web_handler = Qai.tool_handler(grant)
      {web_json, false} = web_handler.("get_wallet_summary", %{})
      web_data = Jason.decode!(web_json)
      assert web_data["wallet_url"] == "/wallet"
      assert web_data["available_ads"]["ads_url"] == "/ads"
      assert web_data["available_ads"]["ad_count"] == 2
    end
  end

  describe "search_wallet_history" do
    test "answers 'what was that thai restaurant I saw yesterday?', groups multi-phase ads, and isolates by MeFile",
         %{user: user, me_file: me_file, male: male, age: age} do
      header = ensure_ledger_header!(me_file, "5.50", "5.50")

      now_utc = ~U[2026-12-01 18:00:00Z]
      yesterday_utc = ~N[2026-11-30 19:30:00]
      today_utc = ~N[2026-12-01 15:00:00]

      thai_ad =
        insert_ad_fixture!(me_file,
          business_name: "Siam Orchid Thai Kitchen",
          ad_title: "Pad Thai & Curry Lunch Special",
          body_copy: "Fresh Bangkok-style Thai dishes on 5th Street.",
          display_url: "siamorchid.example.com",
          ad_label: "Restaurants & Dining",
          amount: "0.35",
          is_current: false
        )

      # Multi-phase entries for the same Thai ad yesterday ($0.10 + $0.25 = $0.35)
      insert_ad_ledger_entry!(
        header,
        me_file,
        thai_ad,
        "0.10",
        yesterday_utc,
        "Ad Jump - Siam Orchid Thai Kitchen"
      )

      insert_ad_ledger_entry!(
        header,
        me_file,
        thai_ad,
        "0.25",
        NaiveDateTime.add(yesterday_utc, 12, :second),
        "Ad Collect - Siam Orchid Thai Kitchen"
      )

      # Unrelated coffee ad today
      coffee_ad =
        insert_ad_fixture!(me_file,
          business_name: "Copper Kettle Coffee",
          ad_title: "Morning Espresso",
          body_copy: "Small-batch espresso roasters.",
          display_url: "copperkettle.example.com",
          ad_label: "Coffee Shops",
          amount: "0.40",
          is_current: false
        )

      insert_ad_ledger_entry!(
        header,
        me_file,
        coffee_ad,
        "0.40",
        today_utc,
        "Ad Collect - Copper Kettle Coffee"
      )

      # Spending entry today (tip)
      tip_entry =
        Repo.insert!(%LedgerEntry{
          ledger_header_id: header.id,
          amt: Decimal.new("-1.00"),
          running_balance: Decimal.new("4.50"),
          description: "Creator Tip - @localnews"
        })

      from(e in LedgerEntry, where: e.id == ^tip_entry.id)
      |> Repo.update_all(set: [created_at: today_utc])

      # Another user's Thai ad must NEVER leak into this MeFile's results
      {:ok, %{user: other_user}} =
        Accounts.register_new_user(%{
          alias: "other-wallet-#{System.unique_integer([:positive])}",
          date_of_birth: ~D[1990-01-01],
          sex_trait_id: male.id,
          age_trait_id: age.id
        })

      other_mf = Accounts.get_me_file_by_user_id(other_user.id)
      other_header = ensure_ledger_header!(other_mf, "1.00", "1.00")

      other_thai =
        insert_ad_fixture!(other_mf,
          business_name: "Secret Other Thai Bistro",
          ad_title: "Other User Ad",
          display_url: "otherthai.example.com",
          ad_label: "Restaurants & Dining",
          is_current: false
        )

      insert_ad_ledger_entry!(
        other_header,
        other_mf,
        other_thai,
        "0.50",
        yesterday_utc,
        "Ad Collect - Secret Other Thai Bistro"
      )

      {json, false} =
        WalletTools.handle(
          "search_wallet_history",
          me_file,
          user,
          %{"query" => "thai restaurant", "days" => 3, "entry_type" => "ads"},
          surface: :messages,
          now: now_utc
        )

      data = Jason.decode!(json)
      assert data["matched_count"] == 1
      assert data["total_earned"] == "$0.35"
      assert data["total_spent"] == "$0.00"

      [item] = data["items"]
      assert item["business_name"] == "Siam Orchid Thai Kitchen"
      assert item["ad_title"] == "Pad Thai & Curry Lunch Special"
      assert item["website"] == "siamorchid.example.com"
      assert item["relative_day"] == "yesterday"
      assert item["amount"] == "+$0.35"

      # Spending filter returns only the tip
      {spend_json, false} =
        WalletTools.handle(
          "search_wallet_history",
          me_file,
          user,
          %{"days" => 7, "entry_type" => "spending"},
          surface: :messages,
          now: now_utc
        )

      spend_data = Jason.decode!(spend_json)
      assert spend_data["matched_count"] == 1
      assert spend_data["total_spent"] == "$1.00"
      assert hd(spend_data["items"])["type"] == "tip"

      # Wired through Qai Messages Tools.handler too
      {:ok, grant} = Qai.enable(me_file.id, user.id)

      {:ok, conn} =
        Messaging.upsert_connection(me_file.id, %{
          provider: "local",
          status: "active",
          connected_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      msg_handler = Tools.handler(user, me_file, grant, conn, true_user: user)
      {via_tools_json, false} = msg_handler.("search_wallet_history", %{"query" => "coffee"})
      via_tools = Jason.decode!(via_tools_json)
      assert Enum.any?(via_tools["items"], &(&1["business_name"] == "Copper Kettle Coffee"))
    end
  end
end
