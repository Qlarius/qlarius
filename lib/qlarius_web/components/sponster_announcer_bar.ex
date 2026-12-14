defmodule QlariusWeb.Components.SponsterAnnouncerBar do
  @moduledoc """
  Fixed bottom Sponster announcer bar shared by Qlink pages, public Tiqit
  Arqade pages, and the third-party embed widget.

  Authed viewers see a compact wallet pill. Anonymous viewers see either:

    * `anon_display: :connect` (default) — READY + Connect strip, or
    * `anon_display: :promo` — rotating promotional banners (up to 80px tall,
      bottom-justified so they overflow ~30px above the 50px bar) plus a
      spinning coin that bounces behind the bar and peeks above it. Used by
      the third-party embed ("recruiter mode"). While the drawer is open the
      promo yields to the READY + Connect strip so engaged visitors always
      have a connect affordance.

  Theme (light/dark) inherits from the nearest `[data-theme]` ancestor — typically
  `<html>` — via shared `wallet-balance-pill` / `btn-wallet-strip-action` styles.
  """
  use Phoenix.Component

  import QlariusWeb.Components.CustomComponentsMobile, only: [wallet_balance: 1]
  import QlariusWeb.Money, only: [format_usd: 1]
  import QlariusWeb.Widgets.UnauthCTA, only: [authed?: 1, wallet_strip_or_connect: 1]

  alias Qlarius.Sponster.PromoSequences

  attr :id_prefix, :string, default: "sponster"
  attr :current_scope, :map, default: nil
  attr :show_sponster_drawer, :boolean, default: false
  attr :on_auth_click, Phoenix.LiveView.JS, default: nil
  attr :connect_href, :string, default: nil
  attr :connect_link_target, :string, default: "_self"
  attr :toggle_event, :string, default: "toggle_sponster_drawer"
  attr :intro_onboard, :boolean, default: false

  attr :anon_display, :atom,
    default: :connect,
    values: [:connect, :promo],
    doc: "Anonymous-viewer center content: READY+Connect strip or rotating promo banners."

  attr :promo_wide_slides, :list, default: nil
  attr :promo_narrow_slides, :list, default: nil
  attr :promo_max_height, :integer, default: nil
  attr :promo_bounce_url, :string, default: nil

  def sponster_announcer_bar(assigns) do
    authed = authed?(assigns.current_scope)
    promo? = !authed && assigns.anon_display == :promo && !assigns.show_sponster_drawer
    fallback = PromoSequences.fallback_slides()

    offered_amount =
      if authed, do: assigns.current_scope.offered_amount || Decimal.new("0"), else: nil

    offered_positive? =
      case offered_amount do
        %Decimal{} = amt -> Decimal.gt?(amt, 0)
        amt when is_number(amt) -> amt > 0
        _ -> false
      end

    wallet_balance =
      if authed, do: assigns.current_scope.wallet_balance || Decimal.new("0"), else: nil

    funds_positive? =
      case wallet_balance do
        %Decimal{} = amt -> Decimal.gt?(amt, 0)
        amt when is_number(amt) -> amt > 0
        _ -> false
      end

    ads_count_int = if authed, do: assigns.current_scope.ads_count || 0, else: 0
    ads_positive? = ads_count_int > 0 and offered_positive?

    show_intro_onboard? =
      authed && assigns.intro_onboard && !assigns.show_sponster_drawer &&
        (funds_positive? || ads_positive?)

    assigns =
      assigns
      |> assign(:authed, authed)
      |> assign(:promo?, promo?)
      |> assign(:wide_slides, slides_or_fallback(assigns.promo_wide_slides, fallback))
      |> assign(:narrow_slides, slides_or_fallback(assigns.promo_narrow_slides, fallback))
      |> assign(:promo_height, promo_height(assigns.promo_max_height))
      |> assign(:bounce_src, assigns.promo_bounce_url || "/images/sponster_us_quarter.png")
      |> assign(
        :ads_count,
        if(authed, do: to_string(ads_count_int), else: "")
      )
      |> assign(:offered, if(authed, do: format_usd(offered_amount), else: ""))
      |> assign(:offered_positive?, offered_positive?)
      |> assign(:funds_positive?, funds_positive?)
      |> assign(:ads_positive?, ads_positive?)
      |> assign(:show_intro_onboard?, show_intro_onboard?)

    ~H"""
    <div
      class="sponster-announcer-bar fixed inset-x-0 bottom-0 flex justify-center isolate"
      style="z-index: 63;"
    >
      <%!-- Intro-onboard peeking callouts: clipped right at the top seam of the 50px bar
           so each speech bubble glides up from behind the bar and recedes back beneath it. --%>
      <%= if @show_intro_onboard? do %>
        <div
          id={"#{@id_prefix}-intro-onboard"}
          phx-hook="IntroOnboardAnnouncer"
          data-id-prefix={@id_prefix}
          data-has-funds={to_string(@funds_positive?)}
          data-has-ads={to_string(@ads_positive?)}
          class="sponster-intro-layer pointer-events-none absolute inset-x-0 z-10 flex justify-center"
        >
          <div class="sponster-intro-stage relative h-[58px] w-full max-w-3xl">
            <%= if @funds_positive? do %>
              <button
                type="button"
                data-intro-beat="funds"
                phx-click="pause_intro_onboard"
                class="sponster-intro-pill"
              >
                <span>You have funds ready to spend</span>
              </button>
            <% end %>
            <%= if @ads_positive? do %>
              <button
                type="button"
                data-intro-beat="ads"
                phx-click={@toggle_event}
                class="sponster-intro-pill"
              >
                <span>...and more where that came from.</span>
              </button>
            <% end %>
          </div>
        </div>
      <% end %>
      <%!-- Coin bounce layer (promo only): 80px tall, clipped, painted behind
           the bar surface so the coin hides behind the bar and peeks above it. --%>
      <%= if @promo? do %>
        <div class="sponster-announcer-coin-layer" aria-hidden="true">
          <div class="spin-bounce-background-item">
            <div class="spinner">
              <img src={@bounce_src} alt="" />
            </div>
          </div>
        </div>
      <% end %>

      <%!-- Bar surface: 50px background/shadow strip. Kept separate from the
           content row so promo banners + coin can overflow above it. --%>
      <div class="sponster-announcer-bar__surface absolute inset-x-0 bottom-0 z-10 h-[50px] bg-base-100" />

      <div class="relative z-20 flex h-[50px] w-full max-w-3xl items-center justify-between gap-2 px-4">
        <div class="sponster-announcer-logo-container shrink-0 md:relative md:z-10" />
        <%= if @promo? do %>
          <%!-- Rotating promo banners: 80px tall, bottom-justified flush with
               the bar bottom, overflowing ~30px above the 50px bar. --%>
          <div class="relative h-[50px] flex-1 min-w-0 px-1">
            <div
              id={"#{@id_prefix}-announcer-promo-carousel-narrow"}
              phx-hook="Carousel"
              phx-update="ignore"
              data-autoplay-interval="4000"
              class="absolute inset-x-0 bottom-0 overflow-hidden md:hidden"
              style={"height: #{@promo_height}px"}
            >
              <%= for slide <- @narrow_slides do %>
                <div class="absolute inset-0 transition-opacity duration-1000 opacity-0" data-slide>
                  <img
                    class="absolute inset-0 h-full w-full object-contain object-bottom"
                    src={slide}
                    alt="Sponster promotion"
                  />
                </div>
              <% end %>
            </div>
            <div
              id={"#{@id_prefix}-announcer-promo-carousel-wide"}
              phx-hook="Carousel"
              phx-update="ignore"
              data-autoplay-interval="4000"
              class="absolute inset-x-0 bottom-0 overflow-hidden max-md:hidden"
              style={"height: #{@promo_height}px"}
            >
              <%= for slide <- @wide_slides do %>
                <div class="absolute inset-0 transition-opacity duration-1000 opacity-0" data-slide>
                  <img
                    class="absolute inset-0 h-full w-full object-contain object-bottom"
                    src={slide}
                    alt="Sponster promotion"
                  />
                </div>
              <% end %>
            </div>
          </div>
        <% else %>
          <div class="flex flex-1 justify-center min-w-0 px-1 md:absolute md:left-1/2 md:top-1/2 md:z-0 md:w-max md:max-w-[min(70%,22rem)] md:-translate-x-1/2 md:-translate-y-1/2 md:px-2">
            <%= if @authed do %>
              <.wallet_balance
                id={"#{@id_prefix}-announcer-wallet-balance"}
                balance={@current_scope.wallet_balance || Decimal.new("0")}
                footer_label="WALLET"
                compact?={true}
              />
            <% else %>
              <div title="Connect your wallet">
                <.wallet_strip_or_connect
                  tray?={false}
                  scope={@current_scope}
                  balance={Decimal.new("0")}
                  id={"#{@id_prefix}-announcer-wallet-strip"}
                  on_click={@on_auth_click}
                  connect_href={@connect_href}
                  connect_link_target={@connect_link_target}
                />
              </div>
            <% end %>
          </div>
        <% end %>
        <button
          type="button"
          id={"#{@id_prefix}-sponster-drawer-toggle"}
          phx-click={@toggle_event}
          title={if @show_sponster_drawer, do: "Hide offers", else: "Show offers"}
          class={[
            "qlink-sponster-drawer-toggle btn-widget btn-widget-emphasis btn-md rounded-full leading-none border-[1.5px]",
            "inline-flex shrink-0 cursor-pointer items-center justify-center gap-2 transition-colors md:relative md:z-10",
            "outline-none focus:outline-none focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content/40"
          ]}
        >
          <%= if @authed do %>
            <span class="inline-flex shrink-0 items-center gap-2 font-bold whitespace-nowrap">
              <span>{@ads_count} {if @ads_count == "1", do: "ad", else: "ads"}</span>
              <span class="h-3.5 w-px bg-base-content/20" aria-hidden="true" />
              <%= if @offered_positive? do %>
                <span class="text-sponster-600 dark:text-sponster-400">+{@offered}</span>
              <% else %>
                <span>{@offered}</span>
              <% end %>
            </span>
          <% else %>
            <span class="text-sm font-bold whitespace-nowrap">
              {if @show_sponster_drawer, do: "Hide", else: "Info"}
            </span>
          <% end %>
          <span class={[
            "hero-chevron-double-up all-animate bg-sponster-600 shrink-0",
            if(@show_sponster_drawer, do: "rotate-180")
          ]} />
        </button>
      </div>
    </div>
    """
  end

  defp slides_or_fallback(slides, _fallback) when is_list(slides) and slides != [], do: slides
  defp slides_or_fallback(_slides, fallback), do: fallback

  defp promo_height(height) when is_integer(height) and height > 0 and height <= 400, do: height
  defp promo_height(_), do: 80
end
