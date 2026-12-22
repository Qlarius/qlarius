defmodule QlariusWeb.HomeLive do
  use QlariusWeb, :live_view

  import QlariusWeb.Components.QaiConnectCard, only: [qai_connect_panel: 1]
  import QlariusWeb.Money
  import QlariusWeb.PWAHelpers

  on_mount {QlariusWeb.DetectMobile, :detect_mobile}

  alias QlariusWeb.Layouts
  alias QlariusWeb.Components.LedgerEntriesList
  alias QlariusWeb.Components.NudgeStrip
  alias QlariusWeb.Components.TagSuggestionCard
  alias Qlarius.ContentSharing
  alias Qlarius.Accounts.SignupEvents
  alias Qlarius.Nudges
  alias Qlarius.Onboarding.SetupPause
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Repo
  alias Qlarius.Sponster.NewSponsorships
  alias Qlarius.Tiqit.Arcade.Arcade
  alias Qlarius.Wallets
  alias Qlarius.Wallets.LedgerHeader
  alias Qlarius.YouData.TagQuality
  alias Qlarius.YouData.TagRecommendations
  alias Qlarius.YouData.TagRecommendations.History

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
      |> assign(:qai_connected, false)
      |> assign(:qai_popover_open, false)
      |> assign(:qai_popover_source, nil)
      |> assign(:home_extras_loading, true)
      |> assign(:active_tiqits_count, nil)
      |> assign(:fleeting_tiqits_count, nil)
      |> assign(:home_wallet_summary, nil)
      |> assign(:recent_entries, [])
      |> assign(:received_gift, nil)
      |> assign(:new_sponsorships?, false)
      |> assign(:tag_suggestion, nil)
      |> assign(:review_trait_count, nil)
      |> assign(:review_status, nil)

    socket =
      if connected?(socket) do
        Messaging.subscribe_me_file(me_file.id)

        start_async(socket, :home_extras, fn ->
          load_home_extras(me_file, scope, trait_count)
        end)
      else
        socket
      end

    {:ok, socket}
  end

  def handle_async(:home_extras, {:ok, extras}, socket) do
    {open_qai_popover?, extras} = Map.pop(extras, :qai_popover_auto_open?, false)

    socket =
      socket
      |> assign(extras)
      |> assign(:home_extras_loading, false)
      |> then(fn s ->
        if open_qai_popover? do
          assign(s, qai_popover_open: true, qai_popover_source: :auto)
        else
          s
        end
      end)

    {:noreply, socket}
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

  def handle_info({:qai_connection_updated, %Connection{} = conn}, socket) do
    active? = Connection.active?(conn)

    socket =
      socket
      |> assign(:qai_connected, active?)
      |> then(fn s ->
        if active? do
          s
          |> assign(:nudges, Enum.reject(s.assigns.nudges, &setup_qai?/1))
          |> assign(
            :setup_offer,
            if(setup_qai?(s.assigns.setup_offer), do: nil, else: s.assigns.setup_offer)
          )
        else
          s
        end
      end)

    {:noreply, socket}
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

        if setup_qai?(nudge) do
          {:noreply, assign(socket, qai_popover_open: true, qai_popover_source: :nudge)}
        else
          {:noreply, push_navigate(socket, to: nudge.href)}
        end
    end
  end

  def handle_event("setup_later", _params, socket) do
    {:noreply, defer_setup(socket)}
  end

  def handle_event("dismiss_qai_popover", _params, socket) do
    if not socket.assigns.qai_connected do
      me_file = socket.assigns.current_scope.user.me_file
      Nudges.dismiss_qai_popover(me_file.id)
    end

    {:noreply, assign(socket, qai_popover_open: false, qai_popover_source: nil)}
  end

  def handle_event("close_qai_popover", _params, socket) do
    {:noreply, assign(socket, qai_popover_open: false, qai_popover_source: nil)}
  end

  def handle_event("tag_suggestion_later", _params, socket) do
    if suggestion = socket.assigns.tag_suggestion do
      History.snooze(socket.assigns.current_scope.user.me_file.id, suggestion.id, "home")
    end

    {:noreply, assign(socket, :tag_suggestion, nil)}
  end

  def handle_event("nudge_dismiss", %{"key" => key}, socket) do
    case find_nudge(socket, key) do
      nil ->
        {:noreply, socket}

      %{dismissible: false} ->
        {:noreply, socket}

      nudge ->
        Nudges.dismiss(socket.assigns.current_scope.user.me_file.id, nudge)
        {:noreply, assign(socket, :nudges, Enum.reject(socket.assigns.nudges, &(&1.key == key)))}
    end
  end

  defp defer_setup(socket) do
    me_file = socket.assigns.current_scope.user.me_file
    SetupPause.defer_for_local_day(me_file, socket.assigns.current_scope.user)

    SignupEvents.record(:setup_deferred, %{
      attempt_id: "mefile:#{me_file.id}:later",
      outcome: "deferred",
      rollout: "followup"
    })

    nudges =
      case socket.assigns.setup_offer do
        %{key: key} = offer when key != "connect_qai_messaging" ->
          if Enum.any?(socket.assigns.nudges, &(&1.key == key)),
            do: socket.assigns.nudges,
            else: [offer | socket.assigns.nudges]

        _ ->
          socket.assigns.nudges
      end

    assign(socket,
      setup_offer: nil,
      nudges: nudges,
      qai_popover_open: false,
      qai_popover_source: nil
    )
  end

  defp find_nudge(socket, key), do: Enum.find(socket.assigns.nudges, &(&1.key == key))

  defp load_home_extras(me_file, scope, trait_count) do
    now = DateTime.utc_now()
    true_user_id = scope && scope.true_user && scope.true_user.id
    followup? = Qlarius.Accounts.SignupRollout.followup_for?("mefile:#{me_file.id}")
    paused? = SetupPause.active?(me_file.id, now)
    nudges = Nudges.for_home(me_file, trait_count, now, true_user_id: true_user_id)
    offer = if followup? and not paused?, do: List.first(nudges)
    Nudges.record_shown(me_file.id, nudges)

    qai_connected? = Messaging.connected?(me_file)

    qai_popover_auto_open? =
      Messaging.configured?() and not qai_connected? and
        not Nudges.qai_popover_dismissed?(me_file.id, now)

    if offer do
      SignupEvents.record(:setup_offered, %{
        attempt_id: "mefile:#{me_file.id}:#{Date.utc_today()}",
        outcome: "offered",
        action_class: "default",
        rollout: Qlarius.Accounts.SignupRollout.group("mefile:#{me_file.id}")
      })
    end

    strip_nudges =
      if offer && not setup_qai?(offer) do
        Enum.reject(nudges, &(&1.key == offer.key))
      else
        nudges
      end

    %{
      nudges: strip_nudges,
      setup_offer: offer,
      setup_followup: followup?,
      qai_connected: qai_connected?,
      qai_popover_auto_open?: qai_popover_auto_open?,
      active_tiqits_count: Arcade.count_active_tiqits(scope),
      fleeting_tiqits_count: Arcade.count_fleeting_tiqits(scope),
      home_wallet_summary: Wallets.consumer_wallet_summary(me_file),
      recent_entries: recent_entries(me_file),
      received_gift: received_gift(me_file),
      new_sponsorships?: NewSponsorships.available?(me_file.id, now),
      tag_suggestion: if(is_nil(offer), do: TagRecommendations.contextual(me_file.id, "home"))
    }
    |> Map.merge(review_traits(me_file))
  end

  defp setup_title(%{title: title}), do: title

  defp setup_action(_offer), do: "Continue"

  defp setup_meta(%{meta: meta}), do: meta
  defp setup_meta(_), do: nil

  defp setup_qai?(%{key: "connect_qai_messaging"}), do: true
  defp setup_qai?(_), do: false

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
                <.icon name="hero-tag" class="h-5 w-5" /> Add tags to your MeFile
              </.link>
            </section>

            <.link
              :if={@new_sponsorships?}
              id="home-new-sponsorships"
              navigate={~p"/ads"}
              class="surface-panel flex min-h-12 items-center justify-between gap-3 px-4 py-3 font-medium text-base-content"
            >
              New sponsorships are available
              <.icon name="hero-chevron-right" class="h-4 w-4 shrink-0 text-base-content/50" />
            </.link>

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
                      <.link
                        navigate={~p"/me_file"}
                        class="home-stat home-stat--interactive home-product__inner-link"
                      >
                        <span class="home-stat__value">{@current_scope.trait_count}</span>
                        <span class="home-stat__label">tags</span>
                      </.link>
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
                      <.link
                        navigate={~p"/ads"}
                        class="home-stat home-stat--interactive home-product__inner-link"
                      >
                        <span class="home-stat__value">{@current_scope.ads_count || 0}</span>
                        <span class="home-stat__label">ads</span>
                      </.link>
                      <.link
                        navigate={~p"/ads"}
                        class="home-stat home-stat--interactive home-product__inner-link"
                      >
                        <span class="home-stat__value">
                          {format_usd(@current_scope.offered_amount)}
                        </span>
                        <span class="home-stat__label">offered</span>
                      </.link>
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

            <TagSuggestionCard.tag_suggestion_card
              id="home-tag-suggestion"
              suggestion={@tag_suggestion}
            />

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

      <.modal
        :if={@qai_popover_open}
        id="home-qai-connect-modal"
        show={true}
        panel_class="w-full max-w-md"
        border_class="ring-1 ring-base-content/10"
        on_cancel={JS.push("dismiss_qai_popover")}
      >
        <.qai_connect_panel
          id="home-qai-connect"
          title_id="home-qai-connect-modal-title"
          framed={false}
          connected={@qai_connected}
          signed_in={true}
          on_continue={JS.push("close_qai_popover")}
          continue_label="Continue to Qadabra"
          on_skip={JS.push("dismiss_qai_popover")}
          skip_label="Later"
        />
      </.modal>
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
  # metric links sit above it so each figure gets the same hover as Stash.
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
    <span :if={@loading} class="skeleton inline-block h-[0.8em] w-[1.2em] rounded-md align-middle"></span>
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
