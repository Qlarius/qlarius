defmodule QlariusWeb.HomeLive do
  use QlariusWeb, :live_view

  import QlariusWeb.Money
  import QlariusWeb.PWAHelpers

  on_mount {QlariusWeb.DetectMobile, :detect_mobile}

  alias QlariusWeb.Layouts
  alias QlariusWeb.Components.LedgerEntriesList
  alias QlariusWeb.Components.NudgeStrip
  alias Qlarius.ContentSharing
  alias Qlarius.Accounts.SignupEvents
  alias Qlarius.Nudges
  alias Qlarius.Onboarding.ContentWelcome
  alias Qlarius.Onboarding.SetupPause
  alias Qlarius.Repo
  alias Qlarius.Tiqit.Arcade.Arcade
  alias Qlarius.Wallets
  alias Qlarius.Wallets.LedgerHeader
  alias Qlarius.YouData.TagQuality

  def mount(_params, session, socket) do
    scope = socket.assigns.current_scope
    me_file = scope.user.me_file
    trait_count = scope.trait_count

    socket =
      socket
      |> assign(:current_path, "/home")
      |> assign(:title, "Home")
      |> init_pwa_assigns(session)
      |> assign(:nudges, [])
      |> assign(:setup_offer, nil)
      |> assign(:setup_followup, false)
      |> assign(:content_welcome, nil)
      |> assign(:home_extras_loading, true)
      |> assign(:active_tiqits_count, nil)
      |> assign(:fleeting_tiqits_count, nil)
      |> assign(:home_wallet_summary, nil)
      |> assign(:recent_entries, [])
      |> assign(:received_gift, nil)
      |> assign(:review_trait_count, nil)
      |> assign(:review_status, nil)

    socket =
      if connected?(socket) do
        start_async(socket, :home_extras, fn ->
          load_home_extras(me_file, scope, trait_count)
        end)
      else
        socket
      end

    {:ok, socket}
  end

  def handle_params(params, _uri, socket) do
    {:noreply, assign(socket, :content_welcome, content_welcome_banner(params))}
  end

  def handle_async(:home_extras, {:ok, extras}, socket) do
    {:noreply, socket |> assign(extras) |> assign(:home_extras_loading, false)}
  end

  def handle_async(:home_extras, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:home_extras_loading, false)
     |> assign(:nudges, [])
     |> assign(:setup_offer, nil)
     |> assign(:active_tiqits_count, 0)
     |> assign(:fleeting_tiqits_count, 0)
     |> assign(:recent_entries, [])
     |> assign(:review_trait_count, 0)
     |> assign(:review_status, nil)}
  end

  def handle_event("pwa_detected", params, socket) do
    handle_pwa_detection(socket, params)
  end

  def handle_event("referral_code_from_storage", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("nudge_tap", %{"key" => key}, socket) do
    case find_nudge(socket, key) do
      nil ->
        {:noreply, socket}

      nudge ->
        Nudges.tap(socket.assigns.current_scope.user.me_file.id, nudge)
        {:noreply, push_navigate(socket, to: nudge.href)}
    end
  end

  def handle_event("setup_later", _params, socket) do
    me_file = socket.assigns.current_scope.user.me_file
    SetupPause.defer_for_local_day(me_file, socket.assigns.current_scope.user)

    SignupEvents.record(:setup_deferred, %{
      attempt_id: "mefile:#{me_file.id}:later",
      outcome: "deferred",
      rollout: "followup"
    })

    {:noreply, assign(socket, setup_offer: nil, nudges: [])}
  end

  def handle_event("nudge_dismiss", %{"key" => key}, socket) do
    case find_nudge(socket, key) do
      nil ->
        {:noreply, socket}

      nudge ->
        Nudges.dismiss(socket.assigns.current_scope.user.me_file.id, nudge)
        {:noreply, assign(socket, :nudges, Enum.reject(socket.assigns.nudges, &(&1.key == key)))}
    end
  end

  defp find_nudge(socket, key), do: Enum.find(socket.assigns.nudges, &(&1.key == key))

  defp load_home_extras(me_file, scope, trait_count) do
    true_user_id = scope && scope.true_user && scope.true_user.id
    followup? = Qlarius.Accounts.SignupRollout.followup_for?("mefile:#{me_file.id}")
    nudges = Nudges.for_home(me_file, trait_count, DateTime.utc_now(), true_user_id: true_user_id)
    offer = if followup?, do: List.first(nudges)
    shown = if followup?, do: Enum.filter([offer], &(&1 != nil)), else: nudges
    Nudges.record_shown(me_file.id, shown)

    if offer do
      SignupEvents.record(:setup_offered, %{
        attempt_id: "mefile:#{me_file.id}:#{Date.utc_today()}",
        outcome: "offered",
        action_class: "default",
        rollout: Qlarius.Accounts.SignupRollout.group("mefile:#{me_file.id}")
      })
    end

    %{
      nudges: if(followup?, do: [], else: nudges),
      setup_offer: offer,
      setup_followup: followup?,
      active_tiqits_count: Arcade.count_active_tiqits(scope),
      fleeting_tiqits_count: Arcade.count_fleeting_tiqits(scope),
      home_wallet_summary: Wallets.consumer_wallet_summary(me_file),
      recent_entries: recent_entries(me_file),
      received_gift: received_gift(me_file)
    }
    |> Map.merge(review_traits(me_file))
  end

  defp setup_title(%{key: "connect_qai_messaging"}), do: "Qai"
  defp setup_title(%{title: title}), do: title

  defp setup_tagline(%{key: "connect_qai_messaging"}), do: "Power your AI"

  defp setup_tagline(%{meta: meta}) when is_binary(meta), do: meta
  defp setup_tagline(_), do: nil

  defp setup_action(%{key: "connect_qai_messaging"}), do: "Connect with Qai"
  defp setup_action(_offer), do: "Continue"

  defp setup_legend(%{key: "connect_qai_messaging"}),
    do:
      "Your personal Qadabra guide and concierge to optimize your data, experience, and profit"

  defp setup_legend(_), do: nil

  # Home card uses its own copy for Qai; keep catalog meta for nudges.
  defp setup_meta(%{key: "connect_qai_messaging"}), do: nil
  defp setup_meta(%{meta: meta}), do: meta
  defp setup_meta(_), do: nil

  defp setup_logo(%{key: "connect_qai_messaging"}),
    do: "/images/qai_logo_color_horiz.svg"

  defp setup_logo(_), do: nil

  defp setup_qai?(%{key: "connect_qai_messaging"}), do: true
  defp setup_qai?(_), do: false

  defp content_welcome_banner(%{"from" => "content_welcome"} = params) do
    next = ContentWelcome.sanitize_action(params["next"])

    destination =
      ContentWelcome.resolve_destination(
        path: params["return_to"],
        origin_url: params["origin_url"]
      )

    %{
      next: next,
      return_to: ContentWelcome.destination_href(destination),
      original_tab_only?: ContentWelcome.original_tab_only?(destination),
      emphasize_content?: next == "content",
      emphasize_setup?: next == "setup"
    }
  end

  defp content_welcome_banner(_), do: nil

  # An installed app opens at /home with a fresh session, so it can't know which
  # gift brought the user here; a recently claimed one leads them back to it.
  @received_gift_window_hours 48

  defp received_gift(me_file) do
    case ContentSharing.recent_claimed_gift(me_file.id, @received_gift_window_hours) do
      %{recipient_tiqit: tiqit, share_invitation: %{content_piece: %{} = piece}} ->
        gift_row(
          piece.title,
          ~p"/arqade/group/#{piece.content_group_id}?#{[content_id: piece.id]}",
          tiqit
        )

      %{recipient_tiqit: tiqit, share_invitation: %{content_group: %{} = group}} ->
        gift_row(group.title, ~p"/arqade/group/#{group.id}", tiqit)

      _ ->
        nil
    end
  end

  defp gift_row(title, path, tiqit) do
    %{title: title, path: path, expires_at: tiqit && tiqit.expires_at}
  end

  # Yellow and red parent traits, the same ones the MeFile status filter lists.
  # Red wins the link when both are present, since that filter shows one color.
  defp review_traits(me_file) do
    counts =
      me_file.id
      |> TagQuality.for_me_file()
      |> Enum.frequencies_by(fn {_id, %{status: status}} -> status end)

    yellow = Map.get(counts, :yellow, 0)
    red = Map.get(counts, :red, 0)

    status =
      cond do
        red > 0 -> "red"
        yellow > 0 -> "yellow"
        true -> nil
      end

    %{review_trait_count: yellow + red, review_status: status}
  end

  @recent_entry_count 3

  defp recent_entries(me_file) do
    case Repo.get_by(LedgerHeader, me_file_id: me_file.id) do
      nil -> []
      header -> Wallets.list_ledger_entries(header.id, 1, @recent_entry_count).entries
    end
  end

  def render(assigns) do
    ~H"""
    <div id="home-pwa-detect" phx-hook="HiPagePWADetect">
      <Layouts.mobile {assigns}>
        <%!-- Phone: one column. Content area 56rem+ (desktop beside the docked menu):
             hero in one row, products in three columns. --%>
        <div class="@container">
          <div class="home-page">
            <section
              :if={@content_welcome}
              class="home-setup"
              aria-labelledby="content-welcome-title"
            >
              <.surface_panel>
                <%= if @content_welcome.emphasize_content? do %>
                  <h2 id="content-welcome-title" class="text-base font-bold text-base-content">
                    You're signed in — jump back to your content
                  </h2>
                  <p class="mt-1 text-sm text-base-content/70">
                    <%= if @content_welcome.original_tab_only? do %>
                      This tab is your Qadabra home. Switch back to your original tab to keep going
                      on that page — we kept it open for you.
                    <% else %>
                      This tab is your Qadabra home. Your original page stayed open in the other tab.
                    <% end %>
                  </p>
                  <div class="mt-4 flex flex-col gap-2 sm:flex-row">
                    <.link
                      :if={@content_welcome.return_to}
                      href={@content_welcome.return_to}
                      class="btn btn-primary rounded-full"
                    >
                      Back to content
                    </.link>
                    <.link
                      navigate={~p"/me_file_builder"}
                      class={[
                        "btn rounded-full",
                        if(@content_welcome.return_to, do: "btn-outline", else: "btn-primary")
                      ]}
                    >
                      Or finish setup later
                    </.link>
                  </div>
                <% else %>
                  <h2 id="content-welcome-title" class="text-base font-bold text-base-content">
                    Let's set up your Qadabra account
                  </h2>
                  <p class="mt-1 text-sm text-base-content/70">
                    A few minutes here unlocks better ads. Meet Qai in Messages when you're ready —
                    he stays well-behaved and only checks in when it's worth it.
                    <%= if @content_welcome.original_tab_only? do %>
                      Your original tab is still open if you want to return there afterward.
                    <% end %>
                  </p>
                  <div class="mt-4 flex flex-col gap-2 sm:flex-row">
                    <.link navigate={~p"/me_file_builder"} class="btn btn-primary rounded-full">
                      Continue setup
                    </.link>
                    <.link navigate={~p"/text/qai?welcome=1"} class="btn btn-outline rounded-full">
                      Meet Qai
                    </.link>
                    <.link
                      :if={@content_welcome.return_to}
                      href={@content_welcome.return_to}
                      class="btn btn-ghost rounded-full"
                    >
                      Back to content
                    </.link>
                  </div>
                <% end %>
              </.surface_panel>
            </section>

            <section class="home-hero" aria-label="Wallet">
              <div class="min-w-0">
                <p class="home-hero__label">Spendable balance</p>
                <p class="home-hero__amount">{format_usd(@current_scope.wallet_balance)}</p>
                <.link navigate={~p"/wallet"} class="home-hero__split">
                  <%= if @home_wallet_summary do %>
                    <span>
                      <span class="tabular-amount">
                        {format_usd(@home_wallet_summary.activity_balance)}
                      </span>
                      activity ·
                      <span class="tabular-amount">
                        {format_usd(@home_wallet_summary.credit_allowance)}
                      </span>
                      credit
                    </span>
                  <% else %>
                    <span class="skeleton inline-block h-4 w-40 rounded align-middle"></span>
                  <% end %>
                  <.icon name="hero-chevron-right" class="h-3.5 w-3.5 shrink-0" />
                </.link>
              </div>

              <.link
                :if={(@current_scope.ads_count || 0) > 0}
                navigate={~p"/ads"}
                class="home-hero__cta btn btn-primary btn-lg rounded-full"
              >
                <.icon name="hero-eye" class="h-5 w-5" />
                <span>
                  Collect
                  <span class="tabular-amount">{format_usd(@current_scope.offered_amount)}</span>
                </span>
                <span class="home-hero__cta-tag">
                  {@current_scope.ads_count} {if @current_scope.ads_count == 1, do: "ad", else: "ads"}
                </span>
              </.link>
              <.link
                :if={(@current_scope.ads_count || 0) == 0}
                navigate={~p"/me_file_builder"}
                class="home-hero__cta btn btn-outline btn-lg rounded-full"
              >
                <.icon name="hero-tag" class="h-5 w-5" /> Add tags for more offers
              </.link>
            </section>

            <section
              :if={@received_gift}
              id="home-received-gift"
              class="surface-panel flex items-center gap-3 p-4"
              aria-label="Your gift"
            >
              <span class="flex size-10 shrink-0 items-center justify-center rounded-full bg-primary/10 text-primary">
                <.icon name="hero-gift" class="size-5" />
              </span>
              <div class="min-w-0 flex-1">
                <p class="text-sm text-base-content/70">Your gift</p>
                <p class="truncate font-semibold text-base-content" title={@received_gift.title}>
                  {@received_gift.title}
                </p>
                <QlariusWeb.Components.TiqitExpirationCountdown.badge
                  :if={@received_gift.expires_at}
                  id="home-received-gift-expires"
                  expires_at={@received_gift.expires_at}
                  class="badge-outline badge-xs mt-1.5 rounded-lg px-2 py-3"
                />
              </div>
              <.link navigate={@received_gift.path} class="btn btn-primary rounded-full shrink-0">
                Open
              </.link>
            </section>

            <section
              :if={@setup_followup && @setup_offer && setup_qai?(@setup_offer)}
              class="home-setup"
              aria-labelledby="home-setup-title"
            >
              <div class="home-products home-setup__products">
                <div class="home-product home-product--qai">
                  <div class="home-product__head">
                    <span class="home-product__chip">
                      <.icon name="hero-chat-bubble-left-ellipsis" class="h-5 w-5" />
                    </span>
                    <div class="min-w-0 flex-1">
                      <.link
                        navigate={@setup_offer.href}
                        id="home-setup-title"
                        class="home-product__link"
                      >
                        {setup_title(@setup_offer)}
                      </.link>
                      <p class="home-product__tagline">{setup_tagline(@setup_offer)}</p>
                    </div>
                    <img
                      src={setup_logo(@setup_offer)}
                      alt="Qai"
                      class="home-product__logo"
                    />
                    <div class="home-product__value">
                      <span class="home-product__v">{setup_action(@setup_offer)}</span>
                    </div>
                    <span class="home-product__chev">
                      <.icon name="hero-chevron-right" class="h-4 w-4" />
                    </span>
                  </div>
                  <div class="home-setup__actions">
                    <.link
                      navigate={@setup_offer.href}
                      class="btn btn-primary rounded-full text-lg home-product__inner-link"
                    >
                      {setup_action(@setup_offer)}
                    </.link>
                    <button
                      type="button"
                      phx-click="setup_later"
                      class="btn btn-ghost rounded-full home-product__inner-link"
                    >
                      Later
                    </button>
                    <p
                      :if={setup_legend(@setup_offer)}
                      class="home-setup__legend home-product__inner-link"
                    >
                      {setup_legend(@setup_offer)}
                    </p>
                  </div>
                </div>
              </div>
            </section>

            <section
              :if={@setup_followup && @setup_offer && not setup_qai?(@setup_offer)}
              class="home-setup"
              aria-labelledby="home-setup-title"
            >
              <.surface_panel>
                <h2 id="home-setup-title" class="text-base font-bold text-base-content">
                  {setup_title(@setup_offer)}
                </h2>
                <p
                  :if={setup_meta(@setup_offer)}
                  class="mt-1 text-sm text-base-content/70"
                >
                  {setup_meta(@setup_offer)}
                </p>
                <div class="mt-4 flex flex-col gap-2 sm:flex-row">
                  <.link navigate={@setup_offer.href} class="btn btn-primary rounded-full text-lg">
                    {setup_action(@setup_offer)}
                  </.link>
                  <button type="button" phx-click="setup_later" class="btn btn-ghost rounded-full">
                    Later
                  </button>
                </div>
              </.surface_panel>
            </section>

            <div>
              <div class="home-section-head">
                <h2 id="home-overview-title">Overview</h2>
              </div>
              <section class="home-products" aria-labelledby="home-overview-title">
                <.home_product
                  navigate={~p"/me_file"}
                  brand="youdata"
                  icon="hero-identification"
                  title="MeFile"
                  tagline="Own your data."
                  logo="/images/YouData_logo_color_horiz.svg"
                  logo_alt="YouData"
                >
                  <:value>
                    <span class="home-product__v">{@current_scope.trait_count}</span>
                    <span class="home-product__l">tags</span>
                    <.link
                      :if={is_integer(@review_trait_count) and @review_trait_count > 0}
                      navigate={~p"/me_file?#{[status: @review_status]}"}
                      class={[
                        "home-product__inner-link text-xs font-medium",
                        @review_status == "red" && "text-error",
                        @review_status == "yellow" && "text-warning"
                      ]}
                    >
                      {@review_trait_count} to review
                    </.link>
                  </:value>
                  <:stats>
                    <div class={[
                      (is_integer(@review_trait_count) and @review_trait_count > 0) &&
                        "home-stat-grid--2"
                    ]}>
                      <div class="home-stat">
                        <span class="home-stat__value">{@current_scope.trait_count}</span>
                        <span class="home-stat__label">tags</span>
                      </div>
                      <.link
                        :if={is_integer(@review_trait_count) and @review_trait_count > 0}
                        navigate={~p"/me_file?#{[status: @review_status]}"}
                        class="home-stat home-stat--interactive home-product__inner-link"
                      >
                        <span class={[
                          "home-stat__value",
                          @review_status == "red" && "text-error",
                          @review_status == "yellow" && "text-warning"
                        ]}>
                          {@review_trait_count}
                        </span>
                        <span class="home-stat__label">to review</span>
                      </.link>
                    </div>
                  </:stats>
                </.home_product>

                <.home_product
                  navigate={~p"/ads"}
                  brand="sponster"
                  icon="hero-play"
                  title="Ads"
                  tagline="Sell your attention."
                  logo="/images/Sponster_logo_color_horiz.svg"
                  logo_alt="Sponster"
                >
                  <:value>
                    <span class="home-product__v">{format_usd(@current_scope.offered_amount)}</span>
                    <span class="home-product__l">{@current_scope.ads_count || 0} offers</span>
                  </:value>
                  <:stats>
                    <div class="home-stat-grid--2">
                      <div class="home-stat">
                        <span class="home-stat__value">{@current_scope.ads_count || 0}</span>
                        <span class="home-stat__label">ads</span>
                      </div>
                      <div class="home-stat">
                        <span class="home-stat__value">
                          {format_usd(@current_scope.offered_amount)}
                        </span>
                        <span class="home-stat__label">offered</span>
                      </div>
                    </div>
                  </:stats>
                </.home_product>

                <.home_product
                  navigate={~p"/tiqits"}
                  brand="tiqit"
                  icon="hero-ticket"
                  title="Stash"
                  tagline="Buy your media."
                  logo="/images/Tiqit_logo_color_horiz.svg"
                  logo_alt="Tiqit"
                >
                  <:value>
                    <span class="home-product__v">
                      <.home_stat_value loading={@home_extras_loading} value={@active_tiqits_count} />
                    </span>
                    <span class="home-product__l">active</span>
                  </:value>
                  <:stats>
                    <div class="home-stat-grid--2">
                      <.link
                        :for={
                          {label, status, value} <- [
                            {"active", "active", @active_tiqits_count},
                            {"fleeting", "expired", @fleeting_tiqits_count}
                          ]
                        }
                        navigate={"/tiqits?status=#{status}"}
                        class="home-stat home-stat--interactive home-product__inner-link"
                      >
                        <span class="home-stat__value">
                          <.home_stat_value loading={@home_extras_loading} value={value} />
                        </span>
                        <span class="home-stat__label">{label}</span>
                      </.link>
                    </div>
                  </:stats>
                </.home_product>
              </section>
            </div>

            <NudgeStrip.nudge_strip id="home-nudges" nudges={@nudges} />

            <section
              :if={@recent_entries != []}
              class="home-activity"
              aria-labelledby="home-activity-title"
            >
              <div class="home-section-head">
                <h2 id="home-activity-title">Recent activity</h2>
                <.link navigate={~p"/wallet"}>See all</.link>
              </div>
              <ul class="home-activity__list surface-panel">
                <li :for={entry <- @recent_entries} class="home-activity__row">
                  <span class="home-activity__icon">
                    <.icon name={LedgerEntriesList.icon_for_entry(entry)} class="h-4 w-4" />
                  </span>
                  <div class="min-w-0 flex-1">
                    <p class="home-activity__title">{entry.description}</p>
                    <p class="home-activity__meta">
                      {activity_meta(entry, @current_scope)}
                    </p>
                  </div>
                  <span class={[
                    "home-activity__amt",
                    Decimal.compare(entry.amt, 0) == :gt && "is-credit"
                  ]}>
                    {signed_usd(entry.amt)}
                  </span>
                </li>
              </ul>
            </section>
          </div>
        </div>
      </Layouts.mobile>
    </div>
    """
  end

  attr :navigate, :string, required: true
  attr :brand, :string, required: true
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :tagline, :string, required: true
  attr :logo, :string, required: true
  attr :logo_alt, :string, required: true
  slot :value, required: true
  slot :stats, required: true

  # A phone row (chip, name, one figure) that becomes a card with full stats in
  # the three-column wide layout. The title link stretches over the whole block;
  # inner links (Stash filters) sit above it.
  defp home_product(assigns) do
    ~H"""
    <div class={["home-product", "home-product--#{@brand}"]}>
      <div class="home-product__head">
        <span class="home-product__chip"><.icon name={@icon} class="h-5 w-5" /></span>
        <div class="min-w-0 flex-1">
          <.link navigate={@navigate} class="home-product__link">{@title}</.link>
          <p class="home-product__tagline">{@tagline}</p>
        </div>
        <img src={@logo} alt={@logo_alt} class="home-product__logo" />
        <div class="home-product__value">{render_slot(@value)}</div>
        <span class="home-product__chev"><.icon name="hero-chevron-right" class="h-4 w-4" /></span>
      </div>
      <div class="home-product__stats">{render_slot(@stats)}</div>
    </div>
    """
  end

  attr :loading, :boolean, required: true
  attr :value, :any, required: true

  defp home_stat_value(assigns) do
    ~H"""
    <span :if={@loading} class="skeleton inline-block h-[0.8em] w-[1.2em] rounded-md align-middle">
    </span>
    <span :if={not @loading}>{@value}</span>
    """
  end

  defp activity_meta(entry, scope) do
    date = Qlarius.DateTime.format_for_user(entry.created_at, scope.user, :month_day)
    Enum.join(Enum.reject([entry.meta_1, date], &is_nil/1), " · ")
  end

  defp signed_usd(amt) do
    sign = if Decimal.compare(amt, 0) == :lt, do: "−", else: "+"
    sign <> format_usd(Decimal.abs(amt))
  end
end
