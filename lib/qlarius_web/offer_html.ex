defmodule QlariusWeb.OfferHTML do
  use QlariusWeb, :html

  # Commented out unused alias - Recipient module not directly referenced (only @recipient assigns used)
  # alias Qlarius.Sponster.{Offer, Recipient}
  alias Qlarius.Sponster.Offer
  # Commented out unused alias - MeFile module not directly referenced (only me_file field access)
  # alias Qlarius.YouData.MeFiles.MeFile
  alias QlariusWeb.Uploaders.ThreeTapBanner
  alias Qlarius.Sponster.Ads.ThreeTap
  # Commented out unused import - Ecto.Query not used in this HTML module
  # import Ecto.Query, except: [update: 2, update: 3]

  import QlariusWeb.Money

  @phase_1_amount Decimal.new("0.05")

  def jump_url(offer, recipient, opts \\ [])

  def jump_url(offer, nil, _opts), do: ~p"/jump/#{offer}"

  def jump_url(offer, recipient, opts) when not is_nil(recipient) do
    # Pass a map into ~p — a prebuilt query string gets URI-encoded
    # (`recipient_id=99` → `recipient_id%3D99`), so /jump/collect never
    # sees recipient_id and the Text/Jump phase skips recipient split.
    # autosplit=0 marks a native tip-only visit. Collect drops the host
    # when it sees that flag. A reader who chose 0% omits the flag, so
    # the hosted recipient_id still receives the fixed credit.
    query =
      if Keyword.get(opts, :tip_only, false) do
        %{recipient_id: recipient.id, autosplit: 0}
      else
        %{recipient_id: recipient.id}
      end

    ~p"/jump/#{offer}?#{query}"
  end

  def jump_url(offer, _recipient, _opts), do: ~p"/jump/#{offer}"

  def offer_skeleton(assigns) do
    ~H"""
    <div
      class="offer-container three-tap-offer-cover surface-panel-shadow surface-panel-fill rounded-md border border-gray-300 dark:border-gray-600 overflow-hidden mb-4"
      style="width: 347px; height: 152px;"
    >
      <div class="p-5 h-full surface-panel-fill flex flex-col justify-between">
        <div class="space-y-2">
          <div class="h-8 w-24 rounded bg-base-content/10 animate-pulse"></div>
          <div class="h-4 w-44 max-w-full rounded bg-base-content/10 animate-pulse"></div>
        </div>
        <div class="flex justify-end">
          <div class="h-6 w-6 rounded bg-base-content/10 animate-pulse"></div>
        </div>
      </div>
    </div>
    """
  end

  attr :phase, :integer, default: 0
  attr :offer, Offer, required: true
  attr :recipient, :any, default: nil
  attr :split_amount, :integer, default: 0
  attr :target, :any, default: nil
  attr :current_scope, :any, required: true
  # See docs/embedded_theming.md for force_light/pub_theme strategy
  attr :force_light, :boolean, default: false
  attr :tip_only, :boolean, default: false

  attr :collect_error?, :boolean, default: false

  def clickable_offer(assigns) do
    phase_2_amount = Decimal.sub(assigns.offer.offer_amt, @phase_1_amount)
    assigns = assign(assigns, :phase_2_amount, phase_2_amount)
    assigns = assign_new(assigns, :target, fn -> nil end)

    ~H"""
    <div
      phx-hook="TapFeedback"
      data-phase={@phase}
      data-theme={if @force_light, do: "light"}
      id={"offer-#{@offer.id}"}
      class={[
        "offer-container three-tap-offer-cover surface-panel-shadow surface-panel-fill relative rounded-md border border-gray-300 overflow-hidden cursor-pointer transition-all duration-300",
        if(!@force_light, do: "dark:border-gray-600")
      ]}
      style="width: 347px; height: 152px;"
    >
      <div class="absolute inset-0 overflow-hidden">
        <div class={[
          "offer-phase phase-0",
          if(@phase > 0, do: "slide-left"),
          if(@phase > 1, do: "hidden")
        ]}>
          <.offer_container
            offer={@offer}
            class="p-5 text-base-content surface-panel-fill"
            target={@target}
            recipient={@recipient}
          >
            <div class={[
              "text-2xl font-bold mb-2 tabular-amount text-sponster-600",
              if(!@force_light, do: "dark:text-sponster-400")
            ]}>
              +{format_usd(@offer.offer_amt)}
            </div>
            <div
              class="mb-4 truncate text-base-content/50"
              title={@offer.media_piece.ad_category.ad_label}
            >
              {@offer.media_piece.ad_category.ad_label}
            </div>
            <div class="flex justify-between w-full">
              <div class="flex items-center">
                <.offer_indicators
                  offer={@offer}
                  ad_category={@offer.media_piece.ad_category}
                  size={:md}
                  force_light={@force_light}
                />
              </div>
              <div class="text-green-600">
                <.icon name="hero-chevron-double-right" class="w-6 h-6" />
              </div>
            </div>
          </.offer_container>
        </div>
      </div>

      <div class="absolute inset-0 overflow-hidden">
        <div class={[
          "offer-phase phase-1",
          if(@phase < 1 || @phase > 2, do: "hidden"),
          if(@phase > 1, do: "slide-up")
        ]}>
          <.offer_container offer={@offer} target={@target} recipient={@recipient}>
            <div class="flex justify-center items-center bg-white">
              <%= if @offer.media_piece.banner_image do %>
                <img
                  src={
                    ThreeTapBanner.url(
                      {@offer.media_piece.banner_image, @offer.media_piece},
                      :original
                    )
                  }
                  alt="Ad image"
                  style="width: 345px; height: 115px;"
                />
              <% else %>
                <div class="w-full h-40 bg-gray-200 flex items-center justify-center">
                  <span class="text-gray-400">No banner</span>
                </div>
              <% end %>
            </div>
            <.click_jump_actions phase_2_amount={@phase_2_amount} force_light={@force_light} />
          </.offer_container>
        </div>
      </div>

      <div class="absolute inset-0 overflow-hidden" style="height: 150px;">
        <div class={"offer-phase phase-2 #{if @phase != 2, do: "hidden"}"}>
          <.offer_container offer={@offer} class="px-3 py-2" target={@target} recipient={@recipient}>
            <a
              class="block w-full h-full"
              href={jump_url(@offer, @recipient, tip_only: @tip_only)}
              target="_blank"
              rel="opener"
            >
              <div class={[
                "truncate text-blue-600 font-bold text-lg underline",
                if(!@force_light, do: "dark:text-blue-300")
              ]}>
                {@offer.media_piece.title}
              </div>
              <div class="text-base-700 text-sm mb-1" style="line-height: 1.05rem">
                {@offer.media_piece.body_copy}
              </div>
              <div class="text-green-500 text-xs">
                {@offer.media_piece.display_url}
              </div>
              <.click_jump_actions
                phase_1_complete?
                phase_2_amount={@phase_2_amount}
                force_light={@force_light}
              />
            </a>
          </.offer_container>
        </div>
      </div>

      <div class="absolute inset-0 overflow-hidden">
        <div class={"offer-phase phase-3 #{if @phase < 3, do: "hidden"}"}>
          <.offer_container
            offer={@offer}
            class="bg-base-300 flex items-center justify-between gap-4 p-5 text-base-content select-none"
            target={@target}
            recipient={@recipient}
          >
            <div class="flex min-w-0 flex-1 flex-col justify-center text-left">
              <div class="text-sm font-semibold text-gray-400">
                Attention Paid™
              </div>
              <% # Get totals from ThreeTap context
              {me_file_collect_total, recipient_collect_total} =
                ThreeTap.calculate_offer_totals(@offer.id, @current_scope.user.me_file.id, @recipient) %>
              <div class="text-sm text-gray-400">
                Collected:
                <span class="text-[15px] font-semibold tabular-amount">
                  {format_usd(me_file_collect_total)}
                </span>
              </div>
              <%= if @recipient && !@tip_only do %>
                <div class="text-sm text-gray-400">
                  Given:
                  <span class="text-[15px] font-semibold tabular-amount">
                    {format_usd(recipient_collect_total)}
                  </span>
                </div>
              <% end %>
            </div>
            <div class="shrink-0 text-green-500">
              <.icon name="hero-check" class="h-8 w-8" />
            </div>
          </.offer_container>
        </div>
      </div>

      <p
        :if={@collect_error?}
        class="pointer-events-none absolute inset-x-0 bottom-0 z-20 bg-error px-3 py-2 text-center text-xs font-semibold text-error-content"
      >
        Payment didn't go through. Tap again to retry.
      </p>
    </div>
    """
  end

  attr :phase_1_complete?, :boolean, default: false
  attr :phase_2_amount, Decimal, required: true
  attr :force_light, :boolean, default: false

  def click_jump_actions(assigns) do
    ~H"""
    <div
      class="flex items-center justify-center text-center text-[13px] font-normal absolute bottom-0 left-0 right-0"
      style="height: 35px;"
    >
      <div
        class={[
          "flex-1 flex items-center justify-center bg-base-200",
          if(!@phase_1_complete?, do: "text-base-content")
        ]}
        style="height: 35px;"
      >
        <%= if @phase_1_complete? do %>
          <.icon name="hero-check" class="text-green-500 w-4 h-4" />
        <% else %>
          <span>TAP: </span>
          <span class={[
            "font-semibold ml-1 tabular-amount text-sponster-600",
            if(!@force_light, do: "dark:text-sponster-400")
          ]}>
            +$0.05
          </span>
        <% end %>
      </div>
      <div
        class={[
          "flex-1 flex items-center justify-center border-l border-gray-300",
          if(!@force_light, do: "dark:border-gray-600"),
          if(@phase_1_complete?,
            do: "bg-base-200 text-base-content",
            else: "bg-base-300 text-base-content/20"
          )
        ]}
        style="height: 35px;"
      >
        <span>JUMP: </span>
        <span class={[
          "font-semibold ml-1 tabular-amount",
          if(@phase_1_complete?, do: "text-sponster-600"),
          if(@phase_1_complete? && !@force_light, do: "dark:text-sponster-400")
        ]}>
          +{format_usd(@phase_2_amount)}
        </span>
      </div>
    </div>
    """
  end

  attr :class, :string, default: nil
  attr :offer, Offer, required: true
  attr :recipient, :any, default: nil
  attr :target, :any, default: nil
  slot :inner_block, required: true

  defp offer_container(assigns) do
    assigns = assign_new(assigns, :target, fn -> nil end)

    ~H"""
    <div
      phx-click="click-offer"
      phx-value-offer-id={@offer.id}
      phx-value-recipient-id={@recipient && @recipient.id}
      phx-target={@target}
      class={[
        "relative overflow-hidden cursor-pointer",
        @class
      ]}
      style="height: 150px;"
    >
      {render_slot(@inner_block)}
    </div>
    """
  end
end
