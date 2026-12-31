defmodule QlariusWeb.Widgets.Arcade.Components do
  use Phoenix.Component

  alias Qlarius.Tiqit.Arcade.ContentGroup
  alias Qlarius.Tiqit.Arcade.ContentPiece
  alias Qlarius.Tiqit.Arcade.TiqitClass
  alias Qlarius.Tiqit.Arcade.Arcade
  alias Qlarius.Wallets
  alias Phoenix.LiveView.JS
  alias QlariusWeb.Layouts
  import QlariusWeb.CoreComponents
  import QlariusWeb.Money
  import QlariusWeb.TiqitClassHTML
  import QlariusWeb.Components.CustomComponentsMobile
  import QlariusWeb.Creators.ContentGroupHTML, only: [piece_list_description: 1]
  import QlariusWeb.Helpers.ImageHelpers, only: [content_image_url: 2]
  import QlariusWeb.Widgets.UnauthCTA, only: [authed?: 1]

  defp pluralize(count, word) do
    word_str = to_string(word)

    if count == 1 do
      word_str
    else
      case word_str do
        "series" -> "series"
        "episode" -> "episodes"
        "piece" -> "pieces"
        w -> w <> "s"
      end
    end
  end

  # Count for header labels. Assoc may be unloaded on piece-focused
  # surfaces (e.g. ArcadeSingleLive) where group/catalog ownership
  # tiqits are optional — skip the parenthetical count rather than
  # crashing on `length(%Ecto.Association.NotLoaded{})`.
  defp assoc_count(list) when is_list(list), do: length(list)
  defp assoc_count(%Ecto.Association.NotLoaded{}), do: nil
  defp assoc_count(_), do: nil

  # `balance` is `nil` for unauthenticated viewers — the grid still
  # renders fully so anon users can browse all Tiqit options; the
  # `select-tiqit-class` LV event is intercepted server-side for
  # unauth and opens the Connect-wallet modal instead.
  attr :balance, :any, required: true
  attr :piece, ContentPiece, required: true
  attr :group, ContentGroup, required: true
  attr :tiqit_up_group_credit, :any, default: nil
  attr :tiqit_up_catalog_credit, :any, default: nil
  attr :tiqit_up_group_count, :integer, default: 0
  attr :tiqit_up_catalog_count, :integer, default: 0
  attr :select_event, :string, default: "select-tiqit-class"
  attr :selected_class_id, :integer, default: nil
  attr :apply_tiqit_up?, :boolean, default: true
  attr :active_tiqit_classes, :list, default: []

  def tiqit_class_grid(assigns) do
    piece = assigns.piece
    group = assigns.group
    catalog = group.catalog
    apply_tiqit_up? = assigns.apply_tiqit_up?

    group_credit =
      if(apply_tiqit_up?, do: assigns.tiqit_up_group_credit, else: Decimal.new(0)) ||
        Decimal.new(0)

    catalog_credit =
      if(apply_tiqit_up?, do: assigns.tiqit_up_catalog_credit, else: Decimal.new(0)) ||
        Decimal.new(0)

    durations =
      [piece, group, catalog]
      |> Enum.flat_map(&for tc <- &1.tiqit_classes, do: tc.duration_hours)
      |> Enum.uniq()
      |> Enum.sort()

    show_group? = Enum.any?(group.tiqit_classes)
    show_catalog? = Enum.any?(catalog.tiqit_classes)

    tiqit_up_credits =
      [
        show_group? &&
          %{
            label: "Entire #{catalog.group_type}",
            credit: group_credit,
            count: assigns.tiqit_up_group_count
          },
        show_catalog? &&
          %{
            label: "Entire #{catalog.type}",
            credit: catalog_credit,
            count: assigns.tiqit_up_catalog_count
          }
      ]
      |> Enum.filter(& &1)
      |> tiqit_up_credit_rows()

    assigns =
      assign(assigns,
        catalog: catalog,
        group_credit: group_credit,
        catalog_credit: catalog_credit,
        tiqit_up_credits: tiqit_up_credits,
        durations: durations,
        group: group,
        piece: piece,
        show_group?: show_group?,
        show_catalog?: show_catalog?,
        group_piece_count: assoc_count(group.content_pieces),
        catalog_group_count: assoc_count(catalog.content_groups)
      )

    ~H"""
    <div class="flex justify-center">
      <div class="overflow-x-auto w-full max-w-4xl">
        <table class="table table-compact !w-auto inline-table mx-auto table-fixed">
          <colgroup>
            <col class="w-40" />
            <col class="w-40" />
            <col :if={@show_group?} class="w-40" />
            <col :if={@show_catalog?} class="w-40" />
          </colgroup>
          <thead class="bg-base-200">
            <tr>
              <th class="w-40 font-semibold text-base-content text-right py-2 px-3 whitespace-nowrap">
              </th>
              <th class="w-40 font-semibold text-base-content text-center py-2 px-3 leading-none">
                This<br />{@catalog.piece_type |> to_string() |> String.capitalize()}
              </th>
              <th
                :if={@show_group?}
                class="w-40 font-semibold text-base-content text-center py-2 px-3 leading-none"
              >
                Entire {@catalog.group_type |> to_string() |> String.capitalize()}<br />
                <span :if={@group_piece_count} class="text-base-content/40 text-xs mt-0">
                  ({@group_piece_count} {pluralize(@group_piece_count, @catalog.piece_type)})
                </span>
              </th>
              <th
                :if={@show_catalog?}
                class="w-40 font-semibold text-base-content text-center py-2 px-3 leading-none"
              >
                Entire {@catalog.type |> to_string() |> String.capitalize()}<br />
                <span :if={@catalog_group_count} class="text-base-content/40 text-xs mt-0">
                  ({@catalog_group_count} {pluralize(@catalog_group_count, @catalog.group_type)})
                </span>
              </th>
            </tr>
          </thead>
          <tbody class="divide-y divide-base-300">
            <tr :for={duration <- @durations}>
              <td class="font-bold text-base-content text-right p-3 whitespace-nowrap">
                {format_tiqit_class_duration(duration)}
                <.icon name="hero-arrow-right" class="w-4 h-4 ml-1 text-base-content/60" />
              </td>
              <td class="w-40 text-center py-1 px-3">
                <%= if class = Enum.find(@piece.tiqit_classes, & &1.duration_hours == duration) do %>
                  <div class="flex justify-center">
                    <.tiqit_class_grid_price
                      balance={@balance}
                      tiqit_class={class}
                      select_event={@select_event}
                      selected_class_id={@selected_class_id}
                      active_tiqit_classes={@active_tiqit_classes}
                    />
                  </div>
                <% else %>
                  <span class="text-base-content/40 text-sm">-</span>
                <% end %>
              </td>
              <%= if @show_group? do %>
                <td class="w-40 text-center py-1 px-3">
                  <%= if class = Enum.find(@group.tiqit_classes, & &1.duration_hours == duration) do %>
                    <div class="flex justify-center">
                      <%= if @apply_tiqit_up? do %>
                        <.tiqit_class_grid_price_with_credit
                          balance={@balance}
                          tiqit_class={class}
                          credit={@group_credit}
                          select_event={@select_event}
                          selected_class_id={@selected_class_id}
                          active_tiqit_classes={@active_tiqit_classes}
                        />
                      <% else %>
                        <.tiqit_class_grid_price
                          balance={@balance}
                          tiqit_class={class}
                          select_event={@select_event}
                          selected_class_id={@selected_class_id}
                          active_tiqit_classes={@active_tiqit_classes}
                        />
                      <% end %>
                    </div>
                  <% else %>
                    <span class="text-base-content/40 text-sm">-</span>
                  <% end %>
                </td>
              <% end %>
              <%= if @show_catalog? do %>
                <td class="w-40 text-center py-1 px-3">
                  <%= if class = Enum.find(@catalog.tiqit_classes, & &1.duration_hours == duration) do %>
                    <div class="flex justify-center">
                      <%= if @apply_tiqit_up? do %>
                        <.tiqit_class_grid_price_with_credit
                          balance={@balance}
                          tiqit_class={class}
                          credit={@catalog_credit}
                          select_event={@select_event}
                          selected_class_id={@selected_class_id}
                          active_tiqit_classes={@active_tiqit_classes}
                        />
                      <% else %>
                        <.tiqit_class_grid_price
                          balance={@balance}
                          tiqit_class={class}
                          select_event={@select_event}
                          selected_class_id={@selected_class_id}
                          active_tiqit_classes={@active_tiqit_classes}
                        />
                      <% end %>
                    </div>
                  <% else %>
                    <span class="text-base-content/40 text-sm">-</span>
                  <% end %>
                </td>
              <% end %>
            </tr>
          </tbody>
        </table>
        <.tiqit_up_credit :if={@tiqit_up_credits != []} rows={@tiqit_up_credits} class="mt-4" />
      </div>
    </div>
    """
  end

  # The series and catalog columns can carry different credits, so a single
  # total is only shown when it is true for every column on screen.
  defp tiqit_up_credit_rows(columns) do
    case Enum.uniq_by(columns, &{Decimal.normalize(&1.credit), &1.count}) do
      [same] -> [%{same | label: nil}]
      _different -> columns
    end
    |> Enum.filter(&Decimal.gt?(&1.credit, 0))
  end

  attr :rows, :list,
    required: true,
    doc: "maps with `:credit`, `:count` and a `:label`, which is nil when one total covers all"

  attr :class, :any, default: nil

  @doc "Tiqit Up credit taken off a purchase, and how many active tiqits it comes from."
  def tiqit_up_credit(assigns) do
    ~H"""
    <div class={["tiqit-up-credit", @class]}>
      <%= case @rows do %>
        <% [%{label: nil} = row] -> %>
          <div class="tiqit-up-credit__row">
            <.icon name="hero-ticket" class="tiqit-up-credit__icon size-5 shrink-0" />
            <div class="tiqit-up-credit__body">
              <span class="tiqit-up-credit__title">Tiqit Up credit</span>
              <.tiqit_up_credit_count count={row.count} />
            </div>
            <span class="tiqit-up-credit__amount">−{format_usd(row.credit)}</span>
          </div>
        <% rows -> %>
          <div class="tiqit-up-credit__row">
            <.icon name="hero-ticket" class="tiqit-up-credit__icon size-5 shrink-0" />
            <span class="tiqit-up-credit__title">Tiqit Up credit</span>
          </div>
          <div :for={row <- rows} class="tiqit-up-credit__row tiqit-up-credit__row--scope">
            <div class="tiqit-up-credit__body">
              <span>{row.label}</span>
              <.tiqit_up_credit_count count={row.count} />
            </div>
            <span class="tiqit-up-credit__amount">−{format_usd(row.credit)}</span>
          </div>
      <% end %>
    </div>
    """
  end

  attr :count, :integer, required: true

  defp tiqit_up_credit_count(assigns) do
    ~H"""
    <span :if={@count > 0} class="tiqit-up-credit__count">
      {@count} active {pluralize(@count, "tiqit")}
    </span>
    """
  end

  attr :tiqit_class, TiqitClass, required: true
  attr :balance, :any, required: true
  attr :credit, :any, required: true
  attr :select_event, :string, default: "select-tiqit-class"
  attr :selected_class_id, :integer, default: nil
  attr :active_tiqit_classes, :list, default: []

  def tiqit_class_grid_price_with_credit(assigns) do
    credit = assigns.credit || Decimal.new(0)
    original = assigns.tiqit_class.price
    adjusted = Decimal.max(Decimal.new(0), Decimal.sub(original, credit))
    has_credit = Decimal.compare(credit, Decimal.new(0)) == :gt

    purchasable? =
      Arcade.tiqit_class_purchasable?(assigns.tiqit_class, assigns.active_tiqit_classes)

    assigns =
      assign(assigns,
        adjusted: adjusted,
        has_credit: has_credit,
        is_free: Decimal.compare(adjusted, Decimal.new(0)) != :gt,
        original: original,
        purchasable?: purchasable?,
        chip_class:
          grid_price_chip_class(assigns.tiqit_class.id, assigns.selected_class_id, purchasable?)
      )

    ~H"""
    <%= if !@purchasable? do %>
      <.tiqit_class_grid_price_locked price={@original} />
    <% else %>
      <%= if @is_free and @has_credit do %>
        <div class="flex flex-col items-center gap-0.5">
          <span class="text-xs text-base-content/40 line-through tabular-amount">
            {format_usd(@original)}
          </span>
          <button
            phx-click={@select_event}
            phx-value-tiqit-class-id={@tiqit_class.id}
            class={@chip_class}
          >
            Free!
          </button>
        </div>
      <% else %>
        <%= if @has_credit do %>
          <%= if Decimal.compare(@balance, @adjusted) != :lt do %>
            <div class="flex flex-col items-center gap-0.5">
              <span class="text-xs text-base-content/40 line-through tabular-amount">
                {format_usd(@original)}
              </span>
              <button
                phx-click={@select_event}
                phx-value-tiqit-class-id={@tiqit_class.id}
                class={@chip_class}
              >
                {format_usd(@adjusted)}
              </button>
            </div>
          <% else %>
            <div class="flex flex-col items-center gap-0.5">
              <span class="text-xs text-base-content/40 line-through tabular-amount">
                {format_usd(@original)}
              </span>
              <div class="btn-widget btn-sm btn-disabled rounded-full tabular-amount px-4">
                {format_usd(@adjusted)}
              </div>
            </div>
          <% end %>
        <% else %>
          <.tiqit_class_grid_price
            balance={@balance}
            tiqit_class={@tiqit_class}
            select_event={@select_event}
            selected_class_id={@selected_class_id}
            active_tiqit_classes={@active_tiqit_classes}
          />
        <% end %>
      <% end %>
    <% end %>
    """
  end

  attr :price, :any, required: true

  defp tiqit_class_grid_price_locked(assigns) do
    ~H"""
    <div
      class="btn-widget btn-sm btn-disabled rounded-full tabular-amount px-3 py-1 cursor-not-allowed opacity-60"
      title="Upgrade only — you already have equal or better access"
    >
      {format_usd(@price, zero_free: true)}
    </div>
    """
  end

  # Balance is `nil` when the viewer is anonymous (no current scope).
  # In that case we render the grid chips as fully clickable — the
  # LV's `select-tiqit-class` handler intercepts unauth clicks and
  # opens the Connect-wallet modal instead of the purchase flow.
  attr :tiqit_class, TiqitClass, required: true
  attr :balance, :any, required: true
  attr :select_event, :string, default: "select-tiqit-class"
  attr :selected_class_id, :integer, default: nil
  attr :active_tiqit_classes, :list, default: []

  def tiqit_class_grid_price(assigns) do
    purchasable? =
      Arcade.tiqit_class_purchasable?(assigns.tiqit_class, assigns.active_tiqit_classes)

    chip_class =
      grid_price_chip_class(assigns.tiqit_class.id, assigns.selected_class_id, purchasable?)

    assigns =
      assigns
      |> assign(:purchasable?, purchasable?)
      |> assign(:chip_class, chip_class)

    ~H"""
    <%= if !@purchasable? do %>
      <.tiqit_class_grid_price_locked price={@tiqit_class.price} />
    <% else %>
      <%= if is_nil(@balance) or Decimal.compare(@balance, @tiqit_class.price) != :lt do %>
        <button
          phx-click={@select_event}
          phx-value-tiqit-class-id={@tiqit_class.id}
          class={@chip_class}
        >
          {format_usd(@tiqit_class.price, zero_free: true)}
        </button>
      <% else %>
        <div class="btn-widget btn-sm btn-disabled rounded-full tabular-amount px-3 py-1">
          {format_usd(@tiqit_class.price, zero_free: true)}
        </div>
      <% end %>
    <% end %>
    """
  end

  defp grid_price_chip_class(class_id, selected_class_id, clickable?) do
    selected? = selected_class_id == class_id

    base =
      if clickable?,
        do: "btn-widget btn-sm rounded-full px-3 py-1 tabular-amount cursor-pointer",
        else: "btn-widget btn-sm rounded-full px-3 py-1 tabular-amount"

    if selected?,
      do: base <> " ring-2 ring-primary ring-offset-1 bg-primary/15 font-semibold",
      else: base
  end

  attr :piece, :map, required: true
  attr :current_scope, :map, default: nil
  attr :event_target, :string, default: "#arcade-pwa-detect"

  def arcade_more_options_popover(assigns) do
    popover_id = "arcade-more-options-#{assigns.piece.id}"

    assigns =
      assigns
      |> assign(:popover_id, popover_id)
      |> assign(:share_gift_disabled?, !authed?(assigns.current_scope))

    ~H"""
    <.popover
      id={@popover_id}
      placement="left"
      position_strategy="fixed"
      trigger_type="click"
      use_floating_size={false}
      class="w-max max-w-[min(20rem,calc(100vw-1.5rem))] min-w-[13rem] p-1.5 shadow-xl"
    >
      <:trigger>
        <button
          type="button"
          class="btn-widget flex h-14 w-14 shrink-0 items-center justify-center rounded-full border-widget-200 !p-0"
          aria-label="More options"
          title="More options"
        >
          <.icon name="hero-ellipsis-horizontal" class="h-5 w-5 shrink-0" />
        </button>
      </:trigger>
      <:content>
        <div class="arqade-menu">
          <button
            type="button"
            phx-click={
              Phoenix.LiveView.JS.dispatch("qlarius:close-popover",
                detail: %{id: @popover_id}
              )
              |> Phoenix.LiveView.JS.push("browse-tiqit-options", target: @event_target)
            }
            class="arqade-menu-row"
          >
            <.icon name="hero-squares-2x2" class="arqade-menu-row__icon" />
            <span>Full purchase options</span>
          </button>
          <.share_gift_option_button
            popover_id={@popover_id}
            event_target={@event_target}
            disabled?={@share_gift_disabled?}
            mode="share"
            icon="hero-arrow-up-on-square"
            label="Share"
          />
          <.share_gift_option_button
            popover_id={@popover_id}
            event_target={@event_target}
            disabled?={@share_gift_disabled?}
            mode="gift"
            icon="hero-gift"
            label="Gift"
          />
        </div>
      </:content>
    </.popover>
    """
  end

  attr :popover_id, :string, required: true
  attr :event_target, :string, required: true
  attr :disabled?, :boolean, required: true
  attr :mode, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true

  defp share_gift_option_button(assigns) do
    ~H"""
    <button
      type="button"
      disabled={@disabled?}
      phx-click={
        unless @disabled? do
          Phoenix.LiveView.JS.dispatch("qlarius:close-popover",
            detail: %{id: @popover_id}
          )
          |> Phoenix.LiveView.JS.push("open-share-gift-modal",
            target: @event_target,
            value: %{mode: @mode}
          )
        end
      }
      class="arqade-menu-row"
      title={if @disabled?, do: "Connect to #{String.downcase(@label)}", else: nil}
    >
      <.icon name={@icon} class="arqade-menu-row__icon" />
      <span>{@label}</span>
    </button>
    """
  end

  attr :balance, Decimal, required: true
  attr :offered_amount, Decimal, default: nil
  attr :ads_count, :integer, default: 0
  attr :id, :string, default: "wallet-balance-arcade-strip"
  attr :daily_gift_available?, :boolean, default: true

  attr :parent_phx_id, :string,
    default: nil,
    doc:
      "When set (inline embed), top-up Sponster pushes `open-sponster-drawer` to the hosting parent LV."

  def wallet_strip(assigns) do
    topup_total =
      topup_offer_total(assigns.offered_amount, assigns.daily_gift_available?)

    ads_n =
      case assigns.ads_count do
        n when is_integer(n) and n >= 0 -> n
        _ -> 0
      end

    assigns =
      assigns
      |> assign(:ads_count, ads_n)
      |> assign(:topup_total, topup_total)
      |> assign(:topup_funds_available?, Decimal.gt?(topup_total, 0))
      |> assign(:topup_button_label, topup_button_label(topup_total))
      |> assign(:sponster_ads_available?, ads_n > 0)

    ~H"""
    <div class="wallet-strip-tray">
      <div class="wallet-strip-tray__row">
        <.wallet_balance id={@id} balance={@balance} footer_label="WALLET" />

        <.popover
          id={"#{@id}-topup"}
          placement="top"
          position_strategy="fixed"
          trigger_type="click"
          use_floating_size={false}
          class="topup-popover w-72 max-w-[calc(100vw-1.5rem)] rounded-2xl! p-2 shadow-xl"
        >
          <:trigger>
            <button class={[
              "btn-wallet-strip-action btn-md leading-none",
              @topup_funds_available? && "connect-strip-cta-border-strobe"
            ]}>
              <.icon name="hero-plus" class="w-4 h-4 shrink-0" />
              <span class="font-bold tabular-amount">{@topup_button_label}</span>
            </button>
          </:trigger>
          <:content>
            <p class="topup-menu__title">Top up wallet</p>
            <div class="topup-menu">
              <button
                type="button"
                id={
                  if @sponster_ads_available?,
                    do: "#{@id}-sponster-open",
                    else: "#{@id}-sponster-open-disabled"
                }
                class="topup-row"
                phx-hook={@sponster_ads_available? && "WalletTopupOpenSponster"}
                data-popover-id={"#{@id}-topup"}
                data-drawer-delay-ms="280"
                data-parent-phx-id={@parent_phx_id}
                disabled={not @sponster_ads_available?}
                title={if not @sponster_ads_available?, do: "No ads available right now"}
              >
                <span class="topup-row__icon">
                  <.icon name="hero-eye" class="size-6" />
                </span>
                <span class="topup-row__body">
                  <span class="topup-row__label">Sponster</span>
                  <%= if @sponster_ads_available? do %>
                    <span class="topup-row__badge" aria-hidden="true">{@ads_count}</span>
                    <span class="sr-only">
                      {@ads_count} {if @ads_count == 1, do: "ad", else: "ads"} ready
                    </span>
                  <% end %>
                </span>
                <span :if={@sponster_ads_available?} class="topup-row__amount">
                  +{format_usd(@offered_amount || Decimal.new(0))}
                </span>
                <span :if={!@sponster_ads_available?} class="topup-row__status">No ads</span>
              </button>

              <button
                type="button"
                id={"#{@id}-daily-gift"}
                class="topup-row"
                phx-click="daily-gift"
                disabled={not @daily_gift_available?}
                title={
                  if not @daily_gift_available?,
                    do: "Collected. Back 24 hours after your claim."
                }
              >
                <span class="topup-row__icon">
                  <.icon name="hero-gift" class="size-5" />
                </span>
                <span class="topup-row__body">
                  <span class="topup-row__label">Daily gift</span>
                </span>
                <span :if={@daily_gift_available?} class="topup-row__amount">
                  +{format_usd(Wallets.daily_gift_amount())}
                </span>
                <span :if={!@daily_gift_available?} class="topup-row__status">Collected</span>
              </button>

              <button type="button" class="topup-row" disabled>
                <span class="topup-row__icon">
                  <.icon name="hero-credit-card" class="size-5" />
                </span>
                <span class="topup-row__body">
                  <span class="topup-row__label">Credit / Debit</span>
                </span>
                <span class="topup-row__status">Soon</span>
              </button>
            </div>
          </:content>
        </.popover>
      </div>
    </div>
    """
  end

  defp topup_offer_total(offered_amount, daily_gift_available?) do
    ads =
      case offered_amount do
        %Decimal{} = d -> d
        _ -> Decimal.new(0)
      end

    gift = if daily_gift_available?, do: Wallets.daily_gift_amount(), else: Decimal.new(0)
    Decimal.add(ads, gift)
  end

  defp topup_button_label(%Decimal{} = total) do
    if Decimal.gt?(total, 0), do: format_usd(total), else: "Top up"
  end

  @doc """
  Responsive grid/list container for Arqade discovery/catalog browse cards.
  """
  def discovery_grid_class(display_mode \\ "tile")

  def discovery_grid_class("list"), do: "flex flex-col gap-2"

  def discovery_grid_class("tile") do
    "grid grid-cols-2 sm:grid-cols-2 md:grid-cols-3 xl:grid-cols-4 gap-2 sm:gap-3"
  end

  attr :display_mode, :string, required: true
  attr :class, :string, default: ""

  def discovery_view_mode_menu(assigns) do
    ~H"""
    <div
      class={[
        "rounded-2xl border border-base-300 bg-base-100 dark:bg-base-200 shadow-lg p-2 flex flex-row gap-1 shrink-0",
        @class
      ]}
      role="menu"
      aria-label="Discovery display mode"
    >
      <button
        :for={mode <- ~w(tile list)}
        type="button"
        phx-click="set_discovery_display_mode"
        phx-value-mode={mode}
        class={[
          "btn btn-sm btn-square btn-ghost",
          @display_mode == mode && "bg-youdata-300/50 dark:bg-youdata-800/50"
        ]}
        aria-label={discovery_display_mode_label(mode)}
        aria-current={@display_mode == mode && "true"}
        role="menuitem"
      >
        <.icon name={discovery_display_mode_icon(mode)} class="h-5 w-5" />
      </button>
    </div>
    """
  end

  attr :display_mode, :string, required: true
  attr :show_view_menu, :boolean, default: false

  def discovery_view_toolbar(assigns) do
    ~H"""
    <div
      id="discovery-view-toolbar"
      class="fixed right-4 z-40 max-w-[calc(100vw-2rem)] pointer-events-none bottom-[calc(var(--mobile-bottom-nav-offset,5.25rem)+0.75rem)]"
    >
      <div
        id="discovery-view-toolbar-inner"
        phx-click-away={@show_view_menu && "hide_discovery_view_menu"}
        class="flex flex-col items-end gap-2 pointer-events-auto"
      >
        <.discovery_view_mode_menu
          :if={@show_view_menu}
          display_mode={@display_mode}
        />

        <button
          type="button"
          phx-click="toggle_discovery_view_menu"
          class={discovery_fab_class(@show_view_menu)}
          aria-label={"View: #{discovery_display_mode_label(@display_mode)}"}
          aria-expanded={to_string(@show_view_menu)}
        >
          <.icon name={discovery_display_mode_icon(@display_mode)} class="h-5 w-5" />
        </button>
      </div>
    </div>
    """
  end

  attr :navigate, :string, required: true
  attr :image_src, :string, required: true
  attr :image_alt, :string, required: true
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  attr :detail, :string, default: nil
  attr :price_info, :map, default: nil
  attr :piece_type, :string, default: nil
  attr :display_mode, :string, default: "tile", values: ~w(tile list)
  attr :elevated, :boolean, default: false
  attr :click_rest, :map, default: %{}
  attr :why_you_kind, :string, default: nil
  attr :why_you_id, :string, default: nil
  attr :why_you_label, :string, default: nil
  attr :why_you_sidebar?, :boolean, default: false

  @doc """
  Browse card for Arqade catalogs and content groups (matches /home and /me_file group shells).
  """
  def discovery_item_card(%{display_mode: "list"} = assigns) do
    ~H"""
    <div class={[
      "group flex items-stretch overflow-hidden transition-shadow duration-200 hover:shadow-md",
      @elevated && "surface-panel surface-panel-shadow",
      !@elevated &&
        "arqade-surface rounded-lg bg-base-200/50 dark:bg-black shadow-sm border border-base-300/60 dark:border-base-content/10"
    ]}>
      <.link
        navigate={@navigate}
        class="flex min-w-0 flex-1 flex-row items-stretch gap-3 p-2 sm:p-2.5 min-h-[4.5rem]"
        {@click_rest}
      >
        <span class="h-16 w-16 sm:h-[4.5rem] sm:w-[4.5rem] shrink-0 overflow-hidden rounded-md">
          <img
            src={@image_src}
            alt={@image_alt}
            class="h-full w-full object-cover bg-base-300/40 dark:bg-base-700/40 transition-transform duration-400 ease-out group-hover:scale-105"
          />
        </span>
        <div class="min-w-0 flex flex-1 flex-col justify-center gap-0.5">
          <h3 class="font-bold text-sm text-base-content leading-snug line-clamp-2">{@title}</h3>
          <p :if={@subtitle} class="text-xs text-base-content/60 truncate">{@subtitle}</p>
          <p :if={@detail} class="text-[11px] text-base-content/50 leading-snug line-clamp-1">
            {@detail}
          </p>
          <div :if={@price_info} class="text-[11px] font-medium">
            <.discovery_price_line price_info={@price_info} piece_type={@piece_type} />
          </div>
        </div>
      </.link>
      <.discovery_why_you_button
        :if={@why_you_label}
        kind={@why_you_kind}
        id={@why_you_id}
        sidebar?={@why_you_sidebar?}
        class="self-center shrink-0 p-2"
      />
    </div>
    """
  end

  def discovery_item_card(assigns) do
    ~H"""
    <div class={[
      "group flex h-full flex-col overflow-hidden transition-shadow duration-200 hover:shadow-md",
      @elevated && "surface-panel surface-panel-shadow",
      !@elevated &&
        "arqade-surface rounded-lg bg-base-200/50 dark:bg-black shadow-sm border-t-2 border-neutral-300 dark:border-neutral-600"
    ]}>
      <.link navigate={@navigate} class="block shrink-0 overflow-hidden" {@click_rest}>
        <img
          src={@image_src}
          alt={@image_alt}
          class="aspect-[4/3] sm:aspect-square w-full object-cover bg-base-300/40 dark:bg-base-700/40 transition-transform duration-400 ease-out group-hover:scale-105"
        />
      </.link>
      <div class="flex flex-col p-2 sm:p-3 min-w-0">
        <.link navigate={@navigate} class="min-w-0" {@click_rest}>
          <h3 class="font-bold text-sm sm:text-base text-base-content leading-snug line-clamp-2">
            {@title}
          </h3>
        </.link>
        <div class="mt-0.5 flex items-end justify-between gap-2">
          <.link navigate={@navigate} class="min-w-0 flex flex-1 flex-col gap-0.5" {@click_rest}>
            <p :if={@subtitle} class="text-xs text-base-content/60 truncate">{@subtitle}</p>
            <p :if={@detail} class="text-[11px] sm:text-xs text-base-content/50 leading-snug">
              {@detail}
            </p>
            <p :if={@price_info} class="text-[11px] sm:text-xs font-medium">
              <.discovery_price_line price_info={@price_info} piece_type={@piece_type} />
            </p>
          </.link>
          <.discovery_why_you_button
            :if={@why_you_label}
            kind={@why_you_kind}
            id={@why_you_id}
            sidebar?={@why_you_sidebar?}
            class="shrink-0"
          />
        </div>
      </div>
    </div>
    """
  end

  attr :kind, :string, required: true
  attr :id, :string, required: true
  attr :sidebar?, :boolean, default: false
  attr :class, :string, default: ""

  defp discovery_why_you_button(assigns) do
    ~H"""
    <button
      type="button"
      phx-click={why_you_click(@sidebar?, @kind, @id)}
      phx-value-kind={@kind}
      phx-value-id={@id}
      class={["btn btn-neutral btn-sm rounded-full", @class]}
    >
      Why you?
    </button>
    """
  end

  attr :price_info, :map, required: true
  attr :piece_type, :string, default: nil

  defp discovery_price_line(assigns) do
    ~H"""
    <span :if={@price_info.min_price} class="text-widget-700">
      from {@price_info.min_price}
    </span>
    <span
      :if={@price_info.min_price && @price_info.free_count > 0}
      class="text-base-content/50"
    >
      ·
    </span>
    <span :if={@price_info.free_count > 0} class="text-base-content/50">
      Includes {@price_info.free_count} FREE {pluralize_discovery_piece_label(
        @piece_type,
        @price_info.free_count
      )}
    </span>
    """
  end

  defp why_you_click(true, kind, id) do
    JS.push("open_why_you", value: %{kind: kind, id: id})
    |> Layouts.toggle_right_sidebar(:on)
  end

  defp why_you_click(false, _kind, _id), do: "open_why_you"

  attr :display_mode, :string, default: "tile", values: ~w(tile list)
  attr :elevated, :boolean, default: false
  attr :count, :integer, default: 8

  @doc """
  Placeholder grid shown while discoverable catalogs load via `assign_async`.
  """
  def discovery_section_skeleton(assigns) do
    ~H"""
    <div class="flex flex-col gap-3" aria-busy="true" aria-label="Loading content">
      <div class="skeleton h-6 w-24"></div>
      <div class={discovery_grid_class(@display_mode)}>
        <.discovery_item_card_skeleton
          :for={_ <- 1..@count}
          display_mode={@display_mode}
          elevated={@elevated}
        />
      </div>
    </div>
    """
  end

  attr :display_mode, :string, default: "tile", values: ~w(tile list)
  attr :elevated, :boolean, default: false

  def discovery_item_card_skeleton(%{display_mode: "list"} = assigns) do
    ~H"""
    <div
      class={[
        "flex flex-row items-stretch gap-3 overflow-hidden p-2 sm:p-2.5 min-h-[4.5rem]",
        @elevated && "surface-panel surface-panel-shadow",
        !@elevated &&
          [
            "arqade-surface rounded-lg bg-base-200/50 dark:bg-black shadow-sm",
            "border border-base-300/60 dark:border-base-content/10"
          ]
      ]}
      aria-hidden="true"
    >
      <div class="skeleton h-16 w-16 sm:h-[4.5rem] sm:w-[4.5rem] shrink-0 rounded-md"></div>
      <div class="min-w-0 flex flex-1 flex-col justify-center gap-1.5">
        <div class="skeleton h-4 w-3/4"></div>
        <div class="skeleton h-3 w-1/2"></div>
        <div class="skeleton h-3 w-2/5"></div>
      </div>
    </div>
    """
  end

  def discovery_item_card_skeleton(assigns) do
    ~H"""
    <div
      class={[
        "flex h-full flex-col overflow-hidden",
        @elevated && "surface-panel surface-panel-shadow",
        !@elevated &&
          [
            "arqade-surface rounded-lg bg-base-200/50 dark:bg-black shadow-sm",
            "border-t-2 border-neutral-300 dark:border-neutral-600"
          ]
      ]}
      aria-hidden="true"
    >
      <div class="skeleton aspect-[4/3] sm:aspect-square w-full"></div>
      <div class="flex flex-1 flex-col gap-2 p-2 sm:p-3">
        <div class="skeleton h-4 w-4/5"></div>
        <div class="skeleton h-3 w-2/3"></div>
        <div class="skeleton h-3 w-1/2"></div>
      </div>
    </div>
    """
  end

  attr :class, :string, default: ""

  @doc """
  Square image + title/subtitle bones matching catalog and creator headers.
  """
  def arqade_header_skeleton(assigns) do
    ~H"""
    <div class={["flex items-center gap-4", @class]} aria-hidden="true">
      <div class="skeleton aspect-square w-16 shrink-0 rounded-lg"></div>
      <div class="min-w-0 flex-1 flex flex-col gap-2">
        <div class="skeleton h-7 w-2/3 max-w-xs"></div>
        <div class="skeleton h-4 w-1/3 max-w-[8rem]"></div>
      </div>
    </div>
    """
  end

  attr :show_header, :boolean, default: true
  attr :in_app_group?, :boolean, default: false

  @doc """
  Group-page placeholder: title, selected-piece hero, and episode rows.
  """
  def arcade_group_page_skeleton(assigns) do
    ~H"""
    <div class="flex flex-col flex-1 min-h-0" aria-busy="true" aria-label="Loading series">
      <div :if={@show_header} class="skeleton h-8 w-56 shrink-0 mb-2"></div>
      <div class={[
        "flex flex-col flex-1 min-h-0 w-full",
        @in_app_group? && "overflow-hidden bg-base-100"
      ]}>
        <div class="flex-1 min-h-0 flex flex-col md:!flex-row md:items-stretch">
          <div class="w-full md:!w-1/2 p-4 md:p-5">
            <div class="flex flex-row gap-3 md:flex-col">
              <div class="skeleton h-28 w-28 md:h-64 md:w-full md:max-w-xs rounded-lg shrink-0"></div>
              <div class="flex-1 flex flex-col gap-2">
                <div class="skeleton h-5 w-4/5"></div>
                <div class="skeleton h-3 w-1/2"></div>
                <div class="skeleton h-12 w-full rounded-full mt-2"></div>
              </div>
            </div>
          </div>
          <div class="w-full md:!w-1/2 border-t md:!border-t-0 md:border-l border-base-300 p-3 md:p-5 flex flex-col gap-2">
            <div class="flex items-center gap-2 mb-1">
              <div class="skeleton h-5 w-24"></div>
              <div class="skeleton h-8 flex-1"></div>
            </div>
            <.arcade_episode_row_skeleton :for={_ <- 1..6} />
          </div>
        </div>
      </div>
    </div>
    """
  end

  def arcade_episode_row_skeleton(assigns) do
    ~H"""
    <div
      class="rounded-lg p-3 flex gap-3 items-stretch border-2 border-base-200"
      aria-hidden="true"
    >
      <div class="skeleton h-16 w-16 rounded-lg shrink-0"></div>
      <div class="min-w-0 flex-1 flex flex-col gap-1.5">
        <div class="skeleton h-4 w-3/4"></div>
        <div class="skeleton h-3 w-1/3"></div>
      </div>
      <div class="skeleton h-6 w-10 shrink-0"></div>
    </div>
    """
  end

  attr :show_header, :boolean, default: true
  attr :fill?, :boolean, default: false

  @doc """
  Single-piece placeholder: title, artwork, copy, and CTA.
  """
  def arcade_single_page_skeleton(assigns) do
    ~H"""
    <div
      class="flex flex-col gap-6"
      aria-busy="true"
      aria-label="Loading content"
      data-widget-loading
    >
      <div :if={@show_header} class="skeleton h-8 w-56"></div>
      <div class={["arqade-single-frame", @fill? && "arqade-single-frame--fill"]}>
        <div class="arqade-single">
          <div class="arqade-single__grid">
            <div class="arqade-single__art">
              <div class="skeleton aspect-square w-full rounded-lg"></div>
            </div>
            <div class="arqade-single__title">
              <div class="skeleton h-8 w-3/4"></div>
            </div>
            <div class="arqade-single__body">
              <div class="flex flex-col gap-2">
                <div class="skeleton h-4 w-full"></div>
                <div class="skeleton h-4 w-full"></div>
                <div class="skeleton h-4 w-2/3"></div>
              </div>
              <div class="skeleton h-14 w-full rounded-full"></div>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp discovery_display_mode_label("tile"), do: "Tiles"
  defp discovery_display_mode_label("list"), do: "List"
  defp discovery_display_mode_label(_), do: "Tiles"

  defp discovery_display_mode_icon("tile"), do: "hero-squares-2x2"
  defp discovery_display_mode_icon("list"), do: "hero-bars-3-bottom-left"
  defp discovery_display_mode_icon(_), do: "hero-squares-2x2"

  defp discovery_fab_class(active?) do
    [
      "mobile-floating-fab btn btn-lg btn-circle shadow-lg",
      "bg-base-100 dark:bg-base-200 text-base-content",
      "hover:bg-base-200 dark:hover:bg-base-300",
      active? && "ring-2 ring-youdata-500/60"
    ]
  end

  defp pluralize_discovery_piece_label(label, 1), do: label || "item"
  defp pluralize_discovery_piece_label("series", _), do: "series"
  defp pluralize_discovery_piece_label("class", _), do: "classes"
  defp pluralize_discovery_piece_label(label, _) when is_binary(label), do: label <> "s"
  defp pluralize_discovery_piece_label(_, _), do: "items"

  @doc """
  Wraps arqade page content in mobile layout, Tiqit public shell, or bare
  widget embed depending on `@base_path`.
  """
  attr :base_path, :string, required: true
  attr :wrap_mobile, :boolean, default: true
  attr :rest, :global

  slot :inner_block, required: true
  slot :slide_over_content
  slot :modals
  slot :floating_actions

  def arqade_page_wrap(assigns) do
    ~H"""
    <%= cond do %>
      <% @base_path == "/tiqit" -> %>
        <QlariusWeb.Components.TiqitArqadeShell.shell {@rest}>
          {render_slot(@inner_block)}
        </QlariusWeb.Components.TiqitArqadeShell.shell>
        {render_slot(@modals)}
        {render_slot(@floating_actions)}
      <% @wrap_mobile -> %>
        <QlariusWeb.Layouts.maybe_mobile wrap={@base_path == ""} {@rest}>
          <:slide_over_content :for={entry <- @slide_over_content}>
            {render_slot(entry)}
          </:slide_over_content>
          <:modals :for={entry <- @modals}>
            {render_slot(entry)}
          </:modals>
          <:floating_actions :for={entry <- @floating_actions}>
            {render_slot(entry)}
          </:floating_actions>
          {render_slot(@inner_block)}
        </QlariusWeb.Layouts.maybe_mobile>
      <% true -> %>
        {render_slot(@inner_block)}
        {render_slot(@modals)}
        {render_slot(@floating_actions)}
        <%!-- List pages scroll inside the iframe; see widget_height.js --%>
        <div :if={@base_path == "/widgets"} hidden data-widget-height="720"></div>
    <% end %>
    """
  end

  @doc """
  Hierarchy navigator for arqade content pages.

  Hidden in widget context (@base_path == "/widgets") since embedded iframes
  don't benefit from hierarchical navigation — the host page controls that.
  In-app, a chevron-up button opens a popover rooted at "Discover".
  """
  attr :crumbs, :list, default: []
  attr :current, :string, default: nil
  attr :title, :string, default: nil
  attr :title_class, :string, default: "text-2xl font-bold text-base-content truncate min-w-0"
  attr :base_path, :string, default: ""
  attr :class, :string, default: nil
  attr :compact, :boolean, default: false

  def arqade_breadcrumbs(assigns) do
    root_path = "#{assigns.base_path}/arqade"

    assigns = assign(assigns, :root_path, root_path)

    ~H"""
    <.hierarchy_nav_popover
      :if={@base_path != "/widgets"}
      root_label="Discover"
      root_path={@root_path}
      crumbs={@crumbs}
      current={@current}
      title={@title}
      title_class={@title_class}
      class={@class}
      size={:xs}
    />
    """
  end

  slot :inner_block, required: true

  def selected_piece_panel(assigns) do
    ~H"""
    <div class="mx-auto flex w-full min-w-0 max-w-[600px] flex-col">
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :reserve_corner?, :boolean,
    default: false,
    doc:
      "true when the card's top-right expand button sits over the hero (no title bar above it): " <>
        "the phone layout's title keeps clear of it"

  attr :piece, :map, required: true
  attr :group, :map, required: true
  attr :variant, :atom, default: :compact
  attr :gift_pending?, :boolean, default: false

  def selected_piece_hero(assigns) do
    ~H"""
    <%= case @variant do %>
      <% v when v in [:responsive, :embed] -> %>
        <.selected_piece_hero_roomy
          piece={@piece}
          group={@group}
          gift_pending?={@gift_pending?}
          class="hidden md:flex"
        />
        <.selected_piece_hero_compact
          piece={@piece}
          group={@group}
          gift_pending?={@gift_pending?}
          reserve_corner?={@reserve_corner?}
          class="md:hidden"
        />
      <% _ -> %>
        <.selected_piece_hero_compact
          piece={@piece}
          group={@group}
          gift_pending?={@gift_pending?}
          reserve_corner?={@reserve_corner?}
        />
    <% end %>
    """
  end

  attr :piece, :map, required: true
  attr :group, :map, required: true
  attr :gift_pending?, :boolean, default: false
  attr :class, :string, default: ""

  defp selected_piece_hero_roomy(assigns) do
    ~H"""
    <div
      data-arqade-hero-roomy
      class={["flex-col gap-3 sm:gap-4 min-w-0", @class]}
    >
      <div class="flex w-full justify-start">
        <img
          data-arqade-selected-image
          src={content_image_url(@piece, @group)}
          alt={@piece.title}
          decoding="async"
          class="block max-h-[330px] w-auto rounded-lg object-contain"
        />
      </div>
      <.selected_piece_hero_copy
        piece={@piece}
        gift_pending?={@gift_pending?}
        id_suffix="roomy"
        class="w-full min-w-0 flex flex-col gap-1.5"
      />
    </div>
    """
  end

  attr :piece, :map, required: true
  attr :group, :map, required: true
  attr :gift_pending?, :boolean, default: false
  attr :reserve_corner?, :boolean, default: false
  attr :class, :string, default: ""

  defp selected_piece_hero_compact(assigns) do
    ~H"""
    <div
      data-arqade-hero-compact
      class={["flex flex-row gap-3 sm:gap-4 items-stretch min-w-0", @class]}
    >
      <div class="shrink-0 self-start w-[clamp(5rem,34%,8.5rem)] max-w-[42%]">
        <img
          data-arqade-selected-image
          src={content_image_url(@piece, @group)}
          alt={@piece.title}
          decoding="async"
          class="block w-full rounded-lg h-auto max-h-[12rem] object-contain"
        />
      </div>
      <.selected_piece_hero_copy
        piece={@piece}
        gift_pending?={@gift_pending?}
        reserve_corner?={@reserve_corner?}
        id_suffix="compact"
        class="min-w-0 flex-1 flex flex-col gap-1.5 min-h-0 self-start"
      />
    </div>
    """
  end

  attr :piece, :map, required: true

  attr :id_suffix, :string,
    required: true,
    doc:
      "layout name (\"roomy\" / \"compact\") appended to the description popover id; " <>
        "the responsive hero renders both layouts at once, so each copy needs its own id"

  attr :gift_pending?, :boolean, default: false
  attr :reserve_corner?, :boolean, default: false
  attr :class, :string, default: "min-w-0 flex flex-col gap-1.5"
  attr :description_line_clamp, :integer, default: 3

  def selected_piece_hero_copy(assigns) do
    assigns =
      assign(
        assigns,
        :description_clamp_class,
        description_clamp_class(assigns.description_line_clamp)
      )

    ~H"""
    <div class={@class}>
      <p
        data-arqade-selected-title
        class={[
          "text-base sm:text-lg font-semibold leading-tight text-base-content [overflow-wrap:anywhere] shrink-0",
          @reserve_corner? && "pr-6"
        ]}
      >
        {@piece.title}
      </p>
      <span
        :if={@gift_pending?}
        class="badge badge-gifted mt-0.5 h-auto w-fit gap-1.5 py-2.5 text-sm shrink-0"
      >
        <.icon name="hero-gift" class="h-4 w-4" /> Gifted
      </span>
      <div class="flex items-center flex-wrap gap-x-3 gap-y-1 text-base-content/60 text-xs shrink-0">
        <span
          data-arqade-selected-episode
          class={[
            "font-semibold text-base-content/70",
            is_nil(ContentPiece.episode_label(@piece)) && "hidden"
          ]}
        >
          {ContentPiece.episode_label(@piece)}
        </span>
        <span class="flex items-center gap-1">
          <.icon name="hero-clock" class="w-3 h-3" />
          <span data-arqade-selected-duration>
            {@piece.duration}
          </span>
        </span>
        <%= if label = piece_published_date_label(@piece) do %>
          <span class="flex items-center gap-1">
            <.icon name="hero-calendar" class="w-3 h-3" />{label}
          </span>
        <% end %>
      </div>
      <.piece_description
        id={"arcade-selected-desc-#{@piece.id}-#{@id_suffix}"}
        description={@piece.description}
        line_clamp={@description_line_clamp}
        class={["text-xs leading-[1.15rem]", @description_clamp_class]}
      />
    </div>
    """
  end

  attr :class, :any, default: "justify-center"

  @doc "\"Access via Tiqit\" line that closes the single piece page and the purchase dialogs."
  def access_via_tiqit(assigns) do
    ~H"""
    <div class={["flex items-center gap-1", @class]}>
      <span class="text-xs text-base-content/40">Access via</span>
      <img src="/images/Tiqit_logo_color_horiz.svg" alt="Tiqit" class="h-6 w-auto" />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :description, :string, default: nil
  attr :line_clamp, :integer, default: 3
  attr :class, :any, default: nil, doc: "text size and line clamp for the preview"
  attr :toggle_class, :string, default: nil

  @doc """
  Clamped description with a "Show full" chip over the end of its last line.
  The full text opens in a popover, so the page around it never moves.
  """
  def piece_description(assigns) do
    ~H"""
    <div
      :if={piece_list_description(@description) != ""}
      class="relative w-full min-w-0 flex flex-col shrink-0"
    >
      <p
        data-arqade-selected-description
        class={[
          "text-base-content/70 [overflow-wrap:anywhere] break-words w-full shrink-0",
          @class
        ]}
      >
        {description_preview_text(@description)}
      </p>
      <.popover
        :if={description_exceeds_preview?(@description, @line_clamp)}
        id={@id}
        placement="top"
        position_strategy="fixed"
        trigger_type="click"
        floating_height_cap={288}
        root_class={"absolute left-0 right-0 bottom-0 z-20 w-full min-w-0 flex justify-end items-end pointer-events-none #{@toggle_class}"}
        trigger_class="group inline-flex shrink-0 pointer-events-auto"
        class="w-[min(22rem,calc(100vw-1.5rem))] px-3 py-2.5 shadow-xl flex flex-col min-h-0"
      >
        <:trigger>
          <button
            type="button"
            class="btn btn-xs h-auto min-h-0 !bg-widget-100 !text-widget-800 !border-widget-300 px-2 py-0.5 font-medium no-underline hover:no-underline hover:!bg-widget-200 hover:!text-widget-900 hover:!border-widget-400 rounded-full whitespace-nowrap shadow-sm"
          >
            <span data-popover-toggle-label="show">Show full</span>
            <span data-popover-toggle-label="hide" class="hidden">Hide full</span>
          </button>
        </:trigger>
        <:content>
          <%!-- One line: `whitespace-pre-line` would show a line break here as a blank first line. --%>
          <p
            class="p-2 sm:p-2.5 min-h-0 flex-1 overflow-y-auto text-sm sm:text-[15px] text-base-content/90 leading-relaxed whitespace-pre-line [overflow-wrap:anywhere]"
            style="line-height: 1.35rem;"
            phx-no-format
          >{piece_list_description(@description)}</p>
        </:content>
      </.popover>
    </div>
    """
  end

  attr :piece, :map, required: true
  attr :group, :map, required: true
  slot :inner_block, required: true, doc: "actions under the description"

  @doc """
  Artwork, title, description and actions for one piece. The layout follows the
  widget's own width (`.arqade-single` in app.css), not the browser window's.
  """
  def single_piece_layout(assigns) do
    ~H"""
    <div class="arqade-single" data-widget-content>
      <div class="arqade-single__grid">
        <div class="arqade-single__art">
          <img src={content_image_url(@piece, @group)} alt={@piece.title} decoding="async" />
        </div>
        <h2 class="arqade-single__title">{@piece.title}</h2>
        <div class="arqade-single__body">
          <.piece_description
            id={"arqade-single-desc-#{@piece.id}"}
            description={@piece.description}
            class="arqade-single__description"
            toggle_class={
              if fits_wide_description?(@piece.description), do: "arqade-single__toggle--narrow"
            }
          />
          {render_slot(@inner_block)}
        </div>
      </div>
    </div>
    """
  end

  defp piece_published_date_label(%ContentPiece{} = piece) do
    case piece_display_date(piece) do
      %Date{} = date -> Calendar.strftime(date, "%b %-d, %Y")
      _ -> nil
    end
  end

  defp piece_display_date(%ContentPiece{date_published: %Date{} = date}), do: date

  defp piece_display_date(%ContentPiece{inserted_at: %DateTime{} = dt}),
    do: DateTime.to_date(dt)

  defp piece_display_date(%ContentPiece{inserted_at: %NaiveDateTime{} = ndt}),
    do: NaiveDateTime.to_date(ndt)

  defp piece_display_date(_), do: nil

  defp description_clamp_class(3), do: "line-clamp-3"
  defp description_clamp_class(_), do: nil

  defp description_exceeds_preview?(nil, _lines), do: false

  defp description_exceeds_preview?(description, lines) do
    t = piece_list_description(description)
    line_blocks = String.split(t, "\n", trim: true)

    t != "" and
      (String.length(t) > description_preview_char_limit(lines) or
         length(line_blocks) > lines)
  end

  defp description_preview_char_limit(_), do: 120

  # The wide single-piece layout shows five lines, which hold about 280 characters.
  defp fits_wide_description?(description),
    do: String.length(piece_list_description(description)) <= 280

  defp description_preview_text(description) do
    description
    |> piece_list_description()
    |> String.replace("\n", " ")
  end
end
