defmodule QlariusWeb.AdsLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Repo
  alias Qlarius.Sponster.Offer
  alias Qlarius.YouData.Traits.Trait
  alias QlariusWeb.Components.AdsComponents
  alias QlariusWeb.OfferHTML

  describe "/ads with no offers" do
    setup %{conn: conn} do
      trait = fn attrs ->
        Repo.insert!(
          struct(
            Trait,
            Map.merge(%{input_type: "text", display_order: 1, modified_by: 0, added_by: 0}, attrs)
          )
        )
      end

      trait.(%{id: 1, trait_name: "Sex"})
      trait.(%{id: 93, trait_name: "Age"})
      trait.(%{id: 3, parent_trait_id: 1, trait_name: "Male"})
      trait.(%{id: 200_093, parent_trait_id: 93, trait_name: "25-34"})

      {:ok, %{user: user}} =
        Accounts.register_new_user(%{
          alias: "ads-lv-#{System.unique_integer([:positive])}",
          date_of_birth: ~D[1990-01-01],
          sex_trait_id: 3,
          age_trait_id: 200_093
        })

      %{conn: log_in_user(conn, user)}
    end

    test "renders the board with both panes and empty states that point to the Builder", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/ads")
      html = render(view)

      assert html =~ ~s(id="ads-board")
      assert html =~ ~s(data-both="false")
      assert html =~ "ads-pane--three_tap"
      assert html =~ "ads-pane--video"
      assert html =~ "No 3-Tap ads available"
      assert html =~ "No video ads available"
      assert html =~ ~s(href="/me_file_builder")
      assert html =~ "What the marks mean"
      assert html =~ "Zip-based"
      assert html =~ "Directory demo ad"
      assert html =~ "Cashable"
      assert html =~ "(post-Beta)"
      refute html =~ "ads-board__tabs"
    end
  end

  describe "ThreeTapStackComponent layout" do
    test "the default stack is one centred column" do
      html =
        render_component(QlariusWeb.ThreeTapStackComponent,
          id: "stack",
          active_offers: [],
          current_scope: nil
        )

      assert html =~ "w-fit mx-auto"
      refute html =~ "three-tap-grid"
    end

    test "layout grid flows the same cards into columns" do
      html =
        render_component(QlariusWeb.ThreeTapStackComponent,
          id: "grid",
          active_offers: [],
          current_scope: nil,
          layout: "grid"
        )

      assert html =~ "three-tap-grid"
      # Cards keep their fixed size
      assert html =~ "width: 347px; height: 152px;"
    end
  end

  describe "video_offer_list_item/1" do
    @offer %{
      id: 7,
      offer_amt: Decimal.new("0.30"),
      matching_tags_snapshot: nil,
      media_run: %{media_piece: %{duration: 30, ad_category: %{ad_label: "Food/Restaurant"}}}
    }

    test "renders a 3-tap-style card with green payout and muted duration + rate" do
      html =
        render_component(&AdsComponents.video_offer_list_item/1,
          offer: @offer,
          rate: Decimal.new("0.01"),
          completed: false
        )

      assert html =~ "video-offer-card"
      assert html =~ "rounded-md"
      assert html =~ "min-h-[152px]"
      assert html =~ "p-5"
      assert html =~ ~s(phx-click="open_video_ad")
      assert html =~ ~s(phx-value-offer_id="7")
      assert html =~ "Food/Restaurant"
      assert html =~ "+$0.30"
      assert html =~ "offer-amount-pill"
      assert html =~ "hero-film"
      assert html =~ "hero-play-circle"
      refute html =~ "hero-chevron-double-right"
      assert html =~ ":30"
      assert html =~ "w-px bg-base-content/20"
      assert html =~ "$0.010/sec"
      refute html =~ "!bg-sponster-200"
      {film_at, _} = :binary.match(html, "hero-film")
      {dur_at, _} = :binary.match(html, ":30")
      {rate_at, _} = :binary.match(html, "$0.010/sec")
      assert film_at < dur_at and dur_at < rate_at
    end

    test "force_light keeps the card in a light theme island" do
      html =
        render_component(&AdsComponents.video_offer_list_item/1,
          offer: @offer,
          rate: Decimal.new("0.01"),
          completed: false,
          force_light: true
        )

      assert html =~ ~s(data-theme="light")
      assert html =~ "+$0.30"
      assert html =~ "offer-amount-pill"
      refute html =~ "dark:border-base-content/30"
    end

    test "a finished row shows the paid cue and does not open again" do
      html =
        render_component(&AdsComponents.video_offer_list_item/1,
          offer: @offer,
          rate: Decimal.new("0.01"),
          completed: true
        )

      assert html =~ "Attention Paid™"
      assert html =~ "hero-check"
      refute html =~ ~s(phx-click="open_video_ad")
    end
  end

  describe "OfferHTML.clickable_offer/1" do
    @three_tap_offer %Offer{
      id: 11,
      offer_amt: Decimal.new("0.15"),
      media_piece: %{
        ad_category: %{ad_label: "Women's Clothing"},
        banner_image: nil,
        title: "Spring Line",
        body_copy: "Fresh styles.",
        display_url: "shop.example.com"
      }
    }

    @scope %{user: %{me_file: %{id: 0}}}

    test "renders wallet-styled Sponster +$ pills on cover and TAP/JUMP footer" do
      html =
        render_component(&OfferHTML.clickable_offer/1,
          offer: @three_tap_offer,
          current_scope: @scope
        )

      assert html =~ "+$0.15"
      assert html =~ "+$0.05"
      assert html =~ "+$0.10"
      assert html =~ "offer-amount-pill"
      assert html =~ "offer-amount-pill--sm"
    end

    test "force_light keeps the card in a light theme island" do
      html =
        render_component(&OfferHTML.clickable_offer/1,
          offer: @three_tap_offer,
          current_scope: @scope,
          force_light: true
        )

      assert html =~ "+$0.15"
      assert html =~ "+$0.05"
      assert html =~ "+$0.10"
      assert html =~ "offer-amount-pill"
      assert html =~ "offer-amount-pill--sm"
      assert html =~ ~s(data-theme="light")
      refute html =~ "dark:border-gray-600"
    end

    test "keeps unreached phases hidden and gives the active TAP cell an opaque background" do
      phase_0_html =
        render_component(&OfferHTML.clickable_offer/1,
          offer: @three_tap_offer,
          current_scope: @scope,
          phase: 0
        )

      assert phase_0_html =~ ~s(class="offer-phase phase-1 hidden")
      assert phase_0_html =~ ~s(class="offer-phase phase-2 hidden")

      phase_1_html =
        render_component(&OfferHTML.clickable_offer/1,
          offer: @three_tap_offer,
          current_scope: @scope,
          phase: 1
        )

      assert phase_1_html =~ ~r/class="offer-phase phase-1\s*"/
      assert phase_1_html =~ ~s(class="offer-phase phase-2 hidden")

      assert phase_1_html =~
               "flex-1 flex items-center justify-center bg-base-200 text-base-content"

      phase_2_html =
        render_component(&OfferHTML.clickable_offer/1,
          offer: @three_tap_offer,
          current_scope: @scope,
          phase: 2
        )

      refute phase_2_html =~ ~s(class="offer-phase phase-2 hidden")
      assert phase_2_html =~ ~r/class="offer-phase phase-2\s*"/
    end
  end
end
