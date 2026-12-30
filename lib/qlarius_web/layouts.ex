defmodule QlariusWeb.Layouts do
  @moduledoc """
  This module holds different layouts used by your application.

  See the `layouts` directory for all templates available.
  The "root" layout is a skeleton rendered as part of the
  application router. The "app" layout is set as the default
  layout on both `use QlariusWeb, :controller` and
  `use QlariusWeb, :live_view`.
  """
  use QlariusWeb, :html

  alias Qlarius.Accounts.Scope
  alias Phoenix.LiveView.JS
  import QlariusWeb.Components.CustomComponentsMobile
  import QlariusWeb.MeFileHTML, only: [parent_traits_display: 1]

  # import QlariusWeb.Money

  embed_templates "layouts/*"

  # Helper functions for InstaTip
  def format_amount(amount) do
    one_dollar = Decimal.new("1.00")
    fifty_cents = Decimal.new("0.50")
    twenty_five_cents = Decimal.new("0.25")

    cond do
      Decimal.compare(amount, one_dollar) == :eq -> "$1"
      Decimal.compare(amount, fifty_cents) == :eq -> "50¢"
      Decimal.compare(amount, twenty_five_cents) == :eq -> "25¢"
      true -> "$#{amount}"
    end
  end

  def format_balance(balance) do
    Decimal.to_string(balance, :normal)
  end

  @sidebar_classes_on "translate-x-0"
  @sidebar_classes_off "-translate-x-full"
  @sidebar_bg_classes_off "opacity-0 pointer-events-none"

  # Set this at compile time based on the actual config
  @debug_enabled Application.compile_env(:qlarius, :debug_enabled, false)

  def toggle_sponster_sidebar(on) when on in [:on, :off] do
    if on == :on do
      JS.add_class(@sidebar_classes_on, to: "#sponster-sidebar")
      |> JS.remove_class(@sidebar_classes_off, to: "#sponster-sidebar")
      |> JS.remove_class(@sidebar_bg_classes_off, to: "#sponster-sidebar-bg")
    else
      JS.remove_class(@sidebar_classes_on, to: "#sponster-sidebar")
      |> JS.add_class(@sidebar_classes_off, to: "#sponster-sidebar")
      |> JS.add_class(@sidebar_bg_classes_off, to: "#sponster-sidebar-bg")
    end
  end

  @doc """
  Tile in the mobile side menu. Plain tiles show a line icon; tiles inside a
  `mobile_menu_brand/1` card set `branded` and pick up the card's `--brand` colour
  for their icon chip.
  """
  attr :navigate, :string, required: true
  attr :icon, :string, default: nil
  attr :image, :string, default: nil
  attr :label, :string, required: true
  attr :meta, :string, default: nil
  attr :active, :boolean, default: false
  attr :branded, :boolean, default: false

  def mobile_menu_tile(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      aria-current={@active && "page"}
      class={[
        "mobile-menu-tile",
        @branded && "mobile-menu-tile--branded",
        @active && "mobile-menu-tile--active"
      ]}
    >
      <span :if={@branded} class="mobile-menu-chip">
        <.icon name={@icon} class="h-4 w-4" />
      </span>
      <img :if={!@branded && @image} src={@image} alt="" class="h-6 w-auto self-start" />
      <.icon :if={!@branded && !@image} name={@icon} class="mobile-menu-tile__icon h-5 w-5" />
      <span class="min-w-0">
        <span class="mobile-menu-tile__label">{@label}</span>
        <span :if={@meta} class="mobile-menu-tile__meta">{@meta}</span>
      </span>
    </.link>
    """
  end

  @doc "Product card in the mobile side menu: wordmark, tagline and two branded tiles."
  attr :logo, :string, required: true
  attr :name, :string, required: true
  attr :tagline, :string, required: true
  attr :color, :string, required: true, doc: "CSS colour for the card tint (and chips by default)"

  attr :chip_color, :string,
    default: nil,
    doc: "Darker chip colour when white icons need contrast"

  slot :inner_block, required: true

  def mobile_menu_brand(assigns) do
    ~H"""
    <section
      class="mobile-menu-brand"
      style={"--brand: #{@color}; --brand-chip: #{@chip_color || @color}"}
      aria-label={@name}
    >
      <div class="mobile-menu-brand__head">
        <img src={@logo} alt={@name} class="h-[18px] w-auto" />
        <span>{@tagline}</span>
      </div>
      <div class="mobile-menu-brand__tiles">
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  @doc """
  Content column width for the consumer shell on tablet and desktop widths
  (see the responsive shell block in app.css). Screens that fill a grid get the
  wide column: Home, Ads, Builder, Arqade, Stash, and MeFile in Tags mode.
  MeFile in List mode keeps its narrower reading width.
  """
  def shell_width(path, tag_display_mode \\ nil)

  def shell_width("/me_file", "tag"), do: "wide"
  def shell_width("/me_file", _mode), do: "column"

  def shell_width(path, _mode) when is_binary(path) do
    if path in ["/home", "/ads", "/referrals"] or
         String.starts_with?(path, ["/me_file_builder", "/arqade", "/content", "/tiqits"]),
       do: "wide",
       else: "column"
  end

  def shell_width(_path, _mode), do: "column"

  @doc "Whether `path` belongs to the menu section rooted at `root`."
  def mobile_menu_active?(nil, _root), do: false
  def mobile_menu_active?(path, "/home"), do: path == "/home"
  def mobile_menu_active?(path, root), do: path == root or String.starts_with?(path, root <> "/")

  # The Builder's own tag pill has nowhere to go.
  defp tag_count_path("/me_file_builder" <> _), do: nil
  defp tag_count_path(_path), do: ~p"/me_file_builder"

  def toggle_right_sidebar(:on), do: toggle_right_sidebar(%JS{}, :on)
  def toggle_right_sidebar(:off), do: toggle_right_sidebar(%JS{}, :off)

  def toggle_right_sidebar(%JS{} = js, :on) do
    js
    |> JS.add_class("translate-x-0", to: "#right-sidebar")
    |> JS.remove_class("translate-x-full", to: "#right-sidebar")
    |> JS.remove_class("opacity-0 pointer-events-none", to: "#right-sidebar-bg")
  end

  def toggle_right_sidebar(%JS{} = js, :off) do
    js
    |> JS.remove_class("translate-x-0", to: "#right-sidebar")
    |> JS.add_class("translate-x-full", to: "#right-sidebar")
    |> JS.add_class("opacity-0 pointer-events-none", to: "#right-sidebar-bg")
  end

  attr :text, :string, required: true
  attr :href, :string, required: true
  attr :icon_name, :string, required: true
  attr :badge, :string, default: nil

  def sponster_bottom_bar_link(assigns) do
    ~H"""
    <.link navigate={@href} class="flex-1 text-gray-600 flex justify-around">
      <div class="flex flex-col items-center justify-center relative h-full w-fit">
        <.icon name={@icon_name} class="h-6 w-6" />
        <span class="mt-1 text-[10px]">{@text}</span>

        <span
          :if={@badge}
          class="absolute -top-1 left-3/4 flex h-5 min-w-5 px-1 items-center justify-center rounded-full bg-green-600 text-white text-[11px]"
        >
          {@badge}
        </span>
      </div>
    </.link>
    """
  end

  def app(assigns) do
    ~H"""
    <div class="min-h-screen mx-auto flex flex-col">
      <.flash_group flash={@flash} />
      <div class="flex-1">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  @doc """
  Subtitle or instructional copy directly under the mobile shell page title row.
  """
  attr :class, :string, default: ""
  slot :inner_block, required: true

  def mobile_page_intro(assigns) do
    ~H"""
    <p class={["mobile-page-intro mb-8", @class]}>
      {render_slot(@inner_block)}
    </p>
    """
  end

  # attr :ads_count, :integer, required: true
  # attr :flash, :map, required: true
  # attr :current_scope, Scope, required: true
  # attr :wallet_balance, Decimal, required: true

  slot :inner_block, required: true

  attr :title, :string, required: true
  attr :flash, :map, required: true
  attr :current_scope, Scope, default: nil
  attr :current_path, :string, default: nil

  def mobile_backup(assigns) do
    ~H"""
    <.flash_group flash={@flash} />

    <div class="min-h-screen bg-base-100 dark:!bg-base-300 flex flex-col">
      <%!-- <%= if (@is_mobile || (assigns[:conn] && Map.get(assigns.conn.assigns, :is_mobile))) do %>
        <div class="h-[env(safe-area-inset-top)] min-h-8 bg-base-50 flex-shrink-0"></div>
      <% end %> --%>

      <div class="container mx-auto px-4 py-6 flex-1 flex flex-col">
        <div class="w-full mb-6 flex items-center flex-shrink-0">
          <div class="w-8 flex justify-start">
            <button class="cursor-pointer" phx-click={toggle_sponster_sidebar(:on)}>
              <.icon name="hero-bars-3" class="h-8 w-8 text-content-base" />
            </button>
          </div>
          <div class="flex-1">
            <h1 class="text-3xl font-bold text-center">{@title}</h1>
          </div>
          <div class="w-8 flex justify-end overflow-x-visible">
            <%= if assigns[:current_scope] do %>
              <%= if assigns[:current_path] && String.starts_with?(assigns[:current_path], "/me_file") do %>
                <.tag_count
                  count={@current_scope.trait_count}
                  navigate={tag_count_path(@current_path)}
                />
              <% else %>
                <.wallet_balance
                  id="wallet-balance-mobile-header"
                  balance={@current_scope.wallet_balance}
                  footer_label="WALLET"
                  link?={false}
                />
              <% end %>
            <% end %>
          </div>
        </div>
        <div class="flex-1 pb-15">
          {render_slot(@inner_block)}
        </div>
        <.debug_assigns {assigns} />
      </div>
    </div>

    <.mobile_sidebar {assigns} />
    <.right_sidebar_drawer {assigns} />

    <%!-- Onboarding tip (shown based on conditions) --%>
    <.onboarding_tip :if={@current_scope} current_path={@current_path} current_scope={@current_scope} />

    <%!-- PWA detection for redirect to /hi (no in-app install UI) --%>
    <div
      :if={@current_scope}
      phx-hook="PWAInstall"
      id="pwa-install-hook"
      class="hidden"
      aria-hidden="true"
    />

    <%!-- bottom dock with correct daisyUI structure and custom positioned indicators --%>
    <div :if={@current_scope} class="dock z-40">
      <button
        class={[assigns[:current_path] == "/home" && "dock-active"]}
        phx-click={JS.navigate(~p"/home")}
      >
        <.icon name="hero-home" class="size-[1.5em]" />
        <span class="dock-label">Home</span>
      </button>

      <button
        class={[
          assigns[:current_path] && String.starts_with?(assigns[:current_path], "/me_file") &&
            "dock-active"
        ]}
        phx-click={JS.navigate(~p"/me_file")}
      >
        <.icon name="hero-identification" class="size-[1.5em]" />
        <span class="dock-label">MeFile</span>
        <%!-- <span
          :if={@current_scope.ads_count > 0}
          class="absolute left-1/2 ml-[4px] top-0 badge badge-xs rounded-full px-1 py-2 text-white !bg-youdata-600"
        >
          {@current_scope.trait_count}
        </span> --%>
      </button>

      <button
        class={[
          "indicator relative",
          assigns[:current_path] && String.starts_with?(assigns[:current_path], "/wallet") &&
            "dock-active"
        ]}
        phx-click={JS.navigate(~p"/wallet")}
      >
        <.icon name="hero-wallet" class="size-[1.5em]" />
        <span class="dock-label">Wallet</span>
        <span class="absolute left-1/2 ml-[4px] top-0 badge badge-xs rounded-full px-1 py-2 text-white !bg-sponster-400">
          {format_usd(@current_scope.wallet_balance)}
        </span>
      </button>

      <button
        class={[
          "indicator relative",
          assigns[:current_path] && String.starts_with?(assigns[:current_path], "/ads") &&
            "dock-active"
        ]}
        phx-click={JS.navigate(~p"/ads")}
      >
        <.icon name="hero-eye" class="size-[1.5em]" />
        <span class="dock-label">Ads</span>
        <span
          :if={@current_scope.ads_count > 0}
          class="absolute left-1/2 ml-[4px] top-0 badge badge-xs rounded-full px-1 py-2 text-white !bg-sponster-400"
        >
          {@current_scope.ads_count}
        </span>
      </button>

      <button phx-click={toggle_sponster_sidebar(:on)}>
        <.icon name="hero-ellipsis-horizontal" class="size-[1.5em]" />
        <span class="dock-label">More</span>
      </button>
    </div>
    """
  end

  slot :inner_block, required: true
  slot :slide_over_content
  slot :modals
  slot :floating_actions

  attr :title, :string, required: true
  attr :flash, :map, required: true
  attr :current_scope, Scope, default: nil
  attr :current_path, :string, default: nil
  attr :slide_over_active, :boolean, default: false
  attr :slide_over_title, :string, default: "Details"
  attr :slide_over_show_wallet, :boolean, default: false
  # When true, the page slot fills the panel's viewport-bounded box and
  # is responsible for its own internal scrolling (e.g. ArcadeLive's
  # episodes column). Default false preserves the legacy behavior where
  # the page itself grows and `.panel-scroll` scrolls the whole page
  # (Wallet, Ads, etc.).
  attr :fixed_viewport, :boolean, default: false

  @doc """
  Conditionally wraps content in the mobile layout.
  When `wrap` is true, renders inside `mobile/1`. When false, renders content directly.
  Used by arcade LiveViews which serve both embedded widgets (no app chrome)
  and in-app pages (full mobile layout with nav/sidebar).
  """
  attr :wrap, :boolean, default: true

  def maybe_mobile(assigns) do
    # Drop slot data (and our own attrs) before splatting into `.mobile/1`;
    # slots are re-forwarded explicitly below so they arrive as slots, not
    # as attributes.
    mobile_assigns =
      Map.drop(assigns, [:wrap, :inner_block, :slide_over_content, :modals, :floating_actions])

    assigns = assign(assigns, :mobile_assigns, mobile_assigns)

    ~H"""
    <%= if @wrap do %>
      <.mobile {@mobile_assigns}>
        <:slide_over_content :for={entry <- assigns[:slide_over_content] || []}>
          {render_slot(entry)}
        </:slide_over_content>
        <:modals :for={entry <- assigns[:modals] || []}>
          {render_slot(entry)}
        </:modals>
        <:floating_actions :for={entry <- assigns[:floating_actions] || []}>
          {render_slot(entry)}
        </:floating_actions>
        {render_slot(@inner_block)}
      </.mobile>
    <% else %>
      {render_slot(@inner_block)}
      {render_slot(assigns[:modals] || [])}
      {render_slot(assigns[:floating_actions] || [])}
    <% end %>
    """
  end

  def mobile(assigns) do
    assigns =
      assigns
      |> Map.put_new(:show_logout_modal, false)
      |> Map.put_new(:is_pwa, false)
      |> Map.put_new(:fixed_viewport, false)

    ~H"""
    <.flash_group flash={@flash} is_pwa={@is_pwa} is_mobile={assigns[:is_mobile] || false} />

    <style phx-no-curly-interpolation>
      /* Mobile shell — full viewport; bottom nav overlays content (fixed) */
      /* Use 100vh (not 100dvh) - dvh causes iOS PWA viewport calculation bugs */
      .mobile-shell {
        display: flex;
        flex-direction: column;
        height: 100vh;
        overflow: hidden;
      }

      /* clip, not just hidden: a hidden box can still be scrolled by focus
         (e.g. opening a dropdown), which slid the slide-over panel into view. */
      .slide-panels {
        flex: 1;
        min-height: 0;
        position: relative;
        width: 100%;
        overflow: hidden;
        overflow: clip;
        z-index: 10;
      }

      /* No default transform — an explicit transform (even identity) creates a
         CSS containing block, which traps fixed-position modals inside the track
         instead of letting them overlay the full viewport. */
      .slide-panels .track {
        display: flex;
        width: 200%;
        height: 100%;
        transition: transform 300ms ease-in-out;
      }
      .slide-panels.active .track {
        transform: translateX(-50%);
      }
      .slide-panels .panel {
        position: relative;
        width: 50%;
        flex: 0 0 50%;
        height: 100%;
        overflow: hidden;
        overflow: clip;
      }
      .slide-panels .panel-scroll {
        position: relative;
        width: 100%;
        height: 100%;
        overflow-y: auto;
        -webkit-overflow-scrolling: touch;
        background-color: var(--color-base-200);
      }

      html[data-theme="dark"] .slide-panels .panel-scroll {
        background-color: var(--color-base-300);
      }
      /* Legacy modal class — originally needed because .track had a default
         transform: translateX(0) which trapped fixed-position modals. Now that
         the default transform is removed, standard <.modal> works correctly.
         Kept for backward compatibility with me_file's tag_edit_modal. */
      /* Dual-pane tag edit modal — keep fixed layout always so open/close translate animates smoothly */
      .slide-panels .modal-dual-pane {
        position: fixed !important;
        top: 0 !important;
        left: 0 !important;
        right: 0 !important;
        bottom: 0 !important;
        width: 100vw !important;
        height: 100vh !important;
        display: flex !important;
        align-items: center !important;
        justify-content: center !important;
        margin: 0 !important;
        transform: none !important;
      }

      /* Letterboxed Home Screen icon: 100vh includes the status bar. */
      html.ios-pwa-letterbox .slide-panels .modal-dual-pane {
        height: 100% !important;
      }

      .slide-panels .modal-dual-pane.modal-open {
        z-index: 60 !important;
      }

      /* Raise panel z-index when modal is open */
      .slide-panels:has(.modal-dual-pane.modal-open) {
        z-index: 60;
      }

      /* Mobile: Bottom drawer style */
      @media (max-width: 639px) {
        .slide-panels .modal-dual-pane {
          align-items: flex-end !important;
        }
      }

      /* Desktop: keep the tag-edit sheet centered in the max-w-4xl column */
      @media (min-width: 640px) {
        .slide-panels .modal-dual-pane .modal-box {
          margin-block: 0 !important;
          margin-inline: auto !important;
        }
      }

      /* Logout modal should appear above sidebar (z-50) */
      #logout-modal {
        z-index: 60 !important;
      }
      /* Hide default close button - we have one in the header */
      #logout-modal-container > div.absolute {
        display: none !important;
      }

      /* Floating action buttons — above liquid glass bottom nav */
      /* z-index 40 keeps it below sidebars (z-50) but above normal content */
      .mobile-shell .floating-action-btn {
        position: fixed;
        right: 1.5rem;
        z-index: 40;
      }
    </style>

    <div
      class="mobile-shell"
      id="mobile-shell"
      phx-hook="MobileWalletSync"
      data-shell-width={shell_width(assigns[:current_path], assigns[:tag_display_mode])}
    >
      <div class={[
        "slide-panels",
        assigns[:slide_over_active] && "active"
      ]}>
        <div class="track">
          <%!-- Main screen panel --%>
          <div class="panel">
            <div class="panel-scroll">
              <%!-- Height is the reported safe-area inset. A letterboxed iOS icon
                   reports 0, and the status bar is already above the page. --%>
              <%= if assigns[:is_pwa] && assigns[:is_mobile] do %>
                <div class="pwa-top-inset flex-shrink-0"></div>
              <% end %>
              <QlariusWeb.Components.PWAInstallPrompt.install_banner
                :if={assigns[:soft_install?]}
                show_banner={assigns[:show_install_banner] || false}
                is_ios={assigns[:is_ios] || false}
                is_android={assigns[:is_android] || false}
              />
              <div class={[
                "page-canvas flex flex-col",
                if(@fixed_viewport, do: "h-full min-h-0", else: "min-h-full")
              ]}>
                <div class={[
                  "container mx-auto px-4 pt-6 flex-1 flex flex-col mobile-layout-content",
                  @fixed_viewport && "min-h-0"
                ]}>
                  <div class="w-full mb-6 flex items-center flex-shrink-0">
                    <div class="w-8 flex justify-start">
                      <button
                        class="shell-menu-button cursor-pointer"
                        phx-click={toggle_sponster_sidebar(:on)}
                        aria-label="Open menu"
                      >
                        <.icon name="hero-bars-3" class="h-8 w-8 text-content-base" />
                      </button>
                    </div>
                    <div class="flex-1">
                      <h1 class="text-3xl font-bold text-center">{@title}</h1>
                    </div>
                    <div class="w-8 flex justify-end overflow-x-visible">
                      <%!-- Home and Wallet lead with the balance itself, so they skip the chip --%>
                      <%= if assigns[:current_scope] && assigns[:current_path] not in ["/home", "/wallet"] do %>
                        <%= if assigns[:current_path] && String.starts_with?(assigns[:current_path], "/me_file") do %>
                          <.tag_count
                            count={@current_scope.trait_count}
                            navigate={tag_count_path(@current_path)}
                          />
                        <% else %>
                          <.link
                            navigate={~p"/wallet"}
                            class="inline-flex"
                            aria-label="Wallet"
                          >
                            <.wallet_balance
                              id="wallet-balance-dual-panel"
                              balance={@current_scope.wallet_balance}
                              footer_label="WALLET"
                              link?={false}
                            />
                          </.link>
                        <% end %>
                      <% end %>
                    </div>
                  </div>
                  <div class={[
                    "flex-1",
                    @fixed_viewport && "min-h-0 flex flex-col"
                  ]}>
                    {render_slot(@inner_block)}
                  </div>
                  <.debug_assigns {assigns} />
                </div>
              </div>
            </div>
          </div>

          <%!-- Slide-over screen panel --%>
          <div class="panel">
            <div class="panel-scroll">
              <%= if assigns[:is_pwa] && assigns[:is_mobile] do %>
                <div class="pwa-top-inset flex-shrink-0"></div>
              <% end %>
              <div class="page-canvas flex flex-col min-h-full">
                <div class="shell-narrow w-full max-w-4xl mx-auto px-4 pt-6 flex-1 flex flex-col mobile-layout-content">
                  <%!-- One row like the main header: round back button, title, optional chip --%>
                  <div class="slide-over-head">
                    <button
                      type="button"
                      phx-click="close_slide_over"
                      class="slide-over-head__back"
                      aria-label="Back"
                    >
                      <.icon name="hero-chevron-left" class="h-5 w-5" />
                    </button>
                    <h1
                      :if={
                        is_binary(assigns[:slide_over_title]) and
                          String.trim(assigns[:slide_over_title]) != ""
                      }
                      class="slide-over-head__title"
                    >
                      {assigns[:slide_over_title]}
                    </h1>
                    <div class="slide-over-head__end">
                      <.link
                        :if={assigns[:slide_over_show_wallet] && assigns[:current_scope]}
                        navigate={~p"/wallet"}
                        class="inline-flex"
                        aria-label="Wallet"
                      >
                        <.wallet_balance
                          id="wallet-balance-slide-over"
                          balance={@current_scope.wallet_balance}
                          footer_label="WALLET"
                          link?={false}
                        />
                      </.link>
                    </div>
                  </div>

                  <div class="flex-1 flex flex-col items-center justify-start min-h-0 overflow-y-auto">
                    <div class="w-full min-h-0">
                      {render_slot(assigns[:slide_over_content] || [])}
                    </div>
                  </div>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>

      <%!-- Modals render outside panel system to overlay both panels --%>
      {render_slot(assigns[:modals] || [])}

      <%!-- Floating actions (like floating buttons) render outside panels --%>
      {render_slot(assigns[:floating_actions] || [])}

      <%!-- Logout confirmation modal (mobile layout only) --%>
      <%= if assigns[:current_scope] && assigns[:show_logout_modal] do %>
        <.modal
          id="logout-modal"
          show={true}
          close_on_click_away={false}
          border_class="border-2 border-primary"
          panel_class="w-[min(100%,28rem)]"
          on_cancel={JS.push("cancel_logout")}
        >
          <div class="bg-base-200 dark:bg-base-300 px-6 py-4 flex items-center justify-between">
            <h3 class="font-bold text-lg">Confirm disconnect</h3>
            <button
              phx-click={JS.push("cancel_logout")}
              type="button"
              class="btn btn-circle btn-ghost btn-sm hover:bg-base-300"
              aria-label={gettext("close")}
            >
              <.icon name="hero-x-mark" class="w-5 h-5" />
            </button>
          </div>
          <div class="p-6">
            <img
              src="/images/qadabra_logo_squares_color.svg"
              alt="Qadabra"
              class="mx-auto mb-3 h-14 w-14 rounded-xl object-contain"
            />
            <p class="py-2">
              This disconnects you from Qadabra for all browser activity on this device,
              including publisher widgets and the browser extension. You can reconnect
              anytime with your mobile number.
            </p>
            <div class="flex w-full gap-3">
              <button
                type="button"
                class="btn btn-ghost rounded-full flex-1"
                phx-click="cancel_logout"
              >
                Cancel
              </button>
              <form action={~p"/logout"} method="post" class="flex-1 min-w-0">
                <input type="hidden" name="_method" value="delete" />
                <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
                <button type="submit" class="btn btn-error rounded-full w-full">
                  Log Out
                </button>
              </form>
            </div>
          </div>
        </.modal>
      <% end %>

      <.mobile_sidebar {assigns} />
      <.right_sidebar_drawer {assigns} />

      <%!-- Onboarding tip (shown based on conditions) --%>
      <.onboarding_tip
        :if={@current_scope}
        current_path={@current_path}
        current_scope={@current_scope}
      />

      <%!-- PWA detection: shows phone browsers the install banner (not on welcome=gift landings) --%>
      <div
        :if={@current_scope}
        phx-hook="PWAInstall"
        id="pwa-install-hook"
        class="hidden"
        aria-hidden="true"
      />
      <%= if assigns[:soft_install?] do %>
        <QlariusWeb.Components.PWAInstallPrompt.ios_install_guide show={
          assigns[:show_ios_guide] || false
        } />
        <QlariusWeb.Components.PWAInstallPrompt.android_install_guide show={
          assigns[:show_android_guide] || false
        } />
      <% end %>

      <%!-- Bottom navigation — fixed liquid glass pill overlaying content --%>
      <.mobile_bottom_nav :if={@current_scope}>
        <.mobile_bottom_nav_item
          icon="hero-home"
          label="Home"
          path={~p"/home"}
          active={assigns[:current_path] == "/home"}
        />
        <.mobile_bottom_nav_item
          icon="hero-identification"
          label="MeFile"
          path={~p"/me_file"}
          active={assigns[:current_path] && String.starts_with?(assigns[:current_path], "/me_file")}
        />
        <.mobile_bottom_nav_item
          icon="hero-wallet"
          label="Wallet"
          path={~p"/wallet"}
          active={assigns[:current_path] && String.starts_with?(assigns[:current_path], "/wallet")}
        />
        <.mobile_bottom_nav_item
          icon="hero-eye"
          label="Ads"
          path={~p"/ads"}
          active={assigns[:current_path] && String.starts_with?(assigns[:current_path], "/ads")}
          badge={@current_scope.ads_count}
        />
        <.mobile_bottom_nav_item
          icon="hero-squares-2x2"
          label="More"
          on_click={toggle_sponster_sidebar(:on)}
          active={false}
        />
      </.mobile_bottom_nav>
    </div>
    """
  end

  # Call this plug in the layout to set the @current_path assign,
  # which must be present for the 'marketers' layout to work.
  def set_current_path(conn, _opts) do
    Plug.Conn.assign(conn, :current_path, conn.request_path)
  end

  # Sets `@base_path` at mount time for LVs in a given live_session.
  # Used by the widgets scope (`/widgets/...`) to pre-declare the
  # `/widgets` prefix. The default main-app scope leaves `base_path`
  # unset, which callers (e.g. `ArcadeLive`) default to `""`.
  #
  # This hook is a cleaner alternative to reading the request URI
  # in `handle_params/3`, which is not allowed on child LiveViews
  # (see `Phoenix.LiveView.Static.disconnected_nested_render/6`).
  # Because live_session `on_mount` hooks only run for router-mounted
  # LiveViews, `base_path` is not leaked into nested `live_render/3`
  # mounts — which receive their own value via the `session:` option.
  def on_mount({:set_base_path, base_path}, _params, _session, socket)
      when is_binary(base_path) do
    {:cont, Phoenix.Component.assign_new(socket, :base_path, fn -> base_path end)}
  end

  def on_mount(:set_current_path, _params, _session, socket) do
    # Only set current_path if it's not already set
    socket =
      if Map.has_key?(socket.assigns, :current_path) do
        socket
      else
        assign(socket, :current_path, "/")
      end

    # Set up hook that preserves manually set paths
    socket =
      Phoenix.LiveView.attach_hook(socket, :set_current_path, :handle_params, fn _params,
                                                                                 uri,
                                                                                 socket ->
        # Only update current_path if it wasn't manually set in mount
        current_path =
          if socket.assigns[:current_path] in ["/", nil] do
            URI.parse(uri).path || "/"
          else
            socket.assigns.current_path
          end

        {:cont, assign(socket, :current_path, current_path)}
      end)

    {:cont, socket}
  end

  attr :flash, :map, required: true
  attr :current_scope, Scope, default: nil

  slot :inner_block

  def marketers(assigns) do
    ~H"""
    <div class="bg-white shadow-md">
      <div class="flex bg-green-500 text-white">
        <%!-- TODO: Route not implemented - was ~p"/trait_groups" (commented out in router lines 66-77) --%>
        <.marketer_navbar_link current_path={@current_path} path="#">
          <.icon name="hero-tag" class="mr-2" />
          <span>Traits</span>
        </.marketer_navbar_link>

        <%!-- TODO: Route not implemented - was ~p"/targets" (route commented out in router line 61) --%>
        <.marketer_navbar_link current_path={@current_path} path="#">
          <.icon name="hero-users" class="mr-2" />
          <span>Targets</span>
        </.marketer_navbar_link>

        <%!-- TODO: Route not implemented - was ~p"/campaigns" (route doesn't exist in router) --%>
        <.marketer_navbar_link current_path={@current_path} path="#">
          <.icon name="hero-speaker-wave" class="mr-2" />
          <span>Campaigns</span>
        </.marketer_navbar_link>

        <%!-- TODO: Route not implemented - was ~p"/media_sequences" (route commented out in router line 63) --%>
        <.marketer_navbar_link current_path={@current_path} path="#">
          <.icon name="hero-numbered-list" class="mr-2" />
          <span>Sequences</span>
        </.marketer_navbar_link>

        <.marketer_navbar_link current_path={@current_path} path={~p"/marketer/media"}>
          <.icon name="hero-photo" class="mr-2" />
          <span>Media</span>
        </.marketer_navbar_link>
      </div>
    </div>

    <div class="container mx-auto px-4 py-8 flex-1">
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :current_path, :string, required: true
  attr :path, :string, required: true

  slot :inner_block

  defp marketer_navbar_link(assigns) do
    ~H"""
    <.link
      class={[
        "flex items-center px-4 py-2 border-r border-green-400",
        String.starts_with?(@current_path, @path) && "bg-green-600"
      ]}
      navigate={@path}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  attr :flash, :map, required: true
  attr :current_scope, Scope, default: nil
  attr :breadcrumbs, :list, default: []

  slot :inner_block, required: true

  def creators(assigns) do
    ~H"""
    <main class="p-4 sm:px-6 lg:px-8 mx-auto">
      <.breadcrumbs crumbs={@breadcrumbs} />

      <div class="py-20">
        <.flash_group flash={@flash} />
        {render_slot(@inner_block)}
      </div>
    </main>
    """
  end

  # def admin(assigns) do
  #   ~H"""
  #   <%= if Map.has_key?(assigns, :inner_content) do %>  # For controllers
  #     <%= @inner_content %>
  #   <% else %>  # For LiveViews
  #     <%= render_slot(@inner_block) %>
  #   <% end %>
  #   """
  # end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
      <.flash_group flash={@flash} is_pwa={@is_pwa} is_mobile={@is_mobile} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"
  attr :is_pwa, :boolean, default: false, doc: "whether running as PWA"
  attr :is_mobile, :boolean, default: false, doc: "whether on mobile device"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite" class="flash-stack">
      <div id="pwa-lifecycle-hook" class="hidden" phx-hook="PwaLifecycle"></div>
      <.flash kind={:info} flash={@flash} is_pwa={@is_pwa} is_mobile={@is_mobile} />
      <.flash kind={:error} flash={@flash} is_pwa={@is_pwa} is_mobile={@is_mobile} />

      <%!-- Connection notices: shown while LiveView reconnects (lost connection)
           or rejoins (server error); they stay until it's back. Both use the
           same wording. Each shows only when its own class is on the page
           (`to:` the selector: an untargeted remove_attribute used to unhide
           the server notice on every disconnect), and as flex so the pill
           keeps its layout. --%>
      <.flash
        id="client-error"
        kind={:info}
        auto_hide={false}
        icon="hero-arrow-path"
        icon_class="motion-safe:animate-spin"
        is_pwa={@is_pwa}
        is_mobile={@is_mobile}
        title={gettext("Hang tight.")}
        phx-disconnected={
          JS.show(to: ".phx-client-error #client-error", display: "flex")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={
          JS.hide(to: "#client-error") |> JS.set_attribute({"hidden", ""}, to: "#client-error")
        }
        hidden
      >
        {gettext("Getting a fresh connection for you.")}
      </.flash>

      <.flash
        id="server-error"
        kind={:info}
        auto_hide={false}
        icon="hero-arrow-path"
        icon_class="motion-safe:animate-spin"
        is_pwa={@is_pwa}
        is_mobile={@is_mobile}
        title={gettext("Hang tight.")}
        phx-disconnected={
          JS.show(to: ".phx-server-error #server-error", display: "flex")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={
          JS.hide(to: "#server-error") |> JS.set_attribute({"hidden", ""}, to: "#server-error")
        }
        hidden
      >
        {gettext("Getting a fresh connection for you.")}
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light
   toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.

  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full cursor-pointer">
      <div class="absolute w-[33%] h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme-mode=light]_&]:left-[33%] [[data-theme-mode=dark]_&]:left-[66%] transition-[left]" />

      <button
        phx-click={JS.dispatch("phx:set-theme", detail: %{theme: "system"})}
        class="flex p-2 cursor-pointer"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        phx-click={JS.dispatch("phx:set-theme", detail: %{theme: "light"})}
        class="flex p-2 cursor-pointer"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        phx-click={JS.dispatch("phx:set-theme", detail: %{theme: "dark"})}
        class="flex p-2 cursor-pointer"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end

  def document_theme(assigns) do
    assigns[:qlink_document_theme] || assigns[:widget_document_theme]
  end

  def document_theme_mode(assigns) do
    cond do
      assigns[:qlink_document_theme] in ["light", "dark"] -> "qlink"
      assigns[:widget_document_theme] in ["light", "dark"] -> "widget"
      assigns[:embed_document] -> "widget-system"
      true -> nil
    end
  end

  def debug_assigns(assigns) do
    if @debug_enabled and System.get_env("DEBUG") == "true" do
      ~H"""
      <pre class="mt-8 p-4 bg-base-100 text-base-content rounded overflow-auto text-sm">
          <%= inspect(assigns, pretty: true) %>
        </pre>
      """
    else
      ~H""
    end
  end
end
