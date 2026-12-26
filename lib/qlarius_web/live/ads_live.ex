defmodule QlariusWeb.AdsLive do
  use QlariusWeb, :live_view

  # Commented out unused alias - MeFile not directly referenced
  # alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.Sponster.NewSponsorships
  alias Qlarius.Sponster.Offers
  # Commented out unused alias - Users not directly referenced
  # alias Qlarius.Accounts.Users
  # Commented out unused alias - User not directly referenced
  # alias Qlarius.Accounts.User
  # Commented out unused aliases - LedgerHeader/LedgerEntry not directly referenced
  # alias Qlarius.Wallets.{LedgerHeader, LedgerEntry}
  # Commented out unused alias - AdEvent not directly referenced
  # alias Qlarius.Sponster.AdEvent
  # Commented out unused import - OfferHTML functions not used in this LiveView
  # import QlariusWeb.OfferHTML
  import QlariusWeb.PWAHelpers
  import QlariusWeb.Components.AdsComponents

  alias Qlarius.Onboarding.SetupInvite
  alias Qlarius.YouData.TagRecommendations
  alias Qlarius.YouData.TagRecommendations.History
  alias QlariusWeb.Components.SetupInviteBanner
  alias QlariusWeb.Components.TagSuggestionCard

  on_mount {QlariusWeb.GetUserIP, :assign_ip}
  on_mount {QlariusWeb.DetectMobile, :detect_mobile}

  @impl true
  def mount(%{"extension" => "true"} = params, _session, socket) do
    IO.puts("=== LIVEVIEW MOUNTING IN EXTENSION CONTEXT ===")
    IO.puts("Params: #{inspect(params)}")

    # Add a visual indicator in the page
    socket = assign(socket, :extension_mode, true)

    socket = assign(socket, :current_path, "/ads")

    host_uri =
      case Phoenix.LiveView.get_connect_info(socket, :uri) do
        nil -> URI.parse("http://localhost")
        uri -> uri
      end

    {show_ad_type_tabs, selected_ad_type} =
      QlariusWeb.Components.AdsComponents.determine_ad_type_display(
        socket.assigns.current_scope.three_tap_ad_count,
        socket.assigns.current_scope.video_ad_count
      )

    socket =
      socket
      |> assign(:active_offers, [])
      |> assign(:tag_suggestion, nil)
      |> assign(:video_offers, [])
      |> assign(:selected_ad_type, selected_ad_type)
      |> assign(:loading, true)
      |> assign(:host_uri, host_uri)
      |> assign(:show_video_player, false)
      |> assign(:current_video_offer, nil)
      |> assign(:video_watched_complete, false)
      |> assign(:show_replay_button, false)
      |> assign(:video_payment_collected, false)
      |> assign(:completed_video_offers, [])
      |> assign(:show_ad_type_tabs, show_ad_type_tabs)
      |> assign_setup_invite()

    if connected?(socket) do
      send(self(), :load_offers)
      {:ok, socket}
    else
      {:ok, socket}
    end
  end

  @impl true
  def mount(_params, session, socket) do
    IO.puts("=== LIVEVIEW MOUNTING IN NORMAL CONTEXT ===")
    socket = assign(socket, :current_path, "/ads")

    host_uri =
      case Phoenix.LiveView.get_connect_info(socket, :uri) do
        nil -> URI.parse("http://localhost")
        uri -> uri
      end

    {show_ad_type_tabs, selected_ad_type} =
      QlariusWeb.Components.AdsComponents.determine_ad_type_display(
        socket.assigns.current_scope.three_tap_ad_count,
        socket.assigns.current_scope.video_ad_count
      )

    socket =
      socket
      |> assign(:active_offers, [])
      |> assign(:tag_suggestion, nil)
      |> assign(:video_offers, [])
      |> assign(:selected_ad_type, selected_ad_type)
      |> assign(:loading, true)
      |> assign(:host_uri, host_uri)
      |> assign(:title, "Ad Wall")
      |> assign(:show_video_player, false)
      |> assign(:current_video_offer, nil)
      |> assign(:video_watched_complete, false)
      |> assign(:show_replay_button, false)
      |> assign(:video_payment_collected, false)
      |> assign(:completed_video_offers, [])
      |> assign(:show_ad_type_tabs, show_ad_type_tabs)
      |> assign(:show_collection_drawer, false)
      |> assign(:drawer_closing, false)
      |> assign_setup_invite()
      |> init_pwa_assigns(session)

    if connected?(socket) do
      send(self(), :load_offers)
      {:ok, socket}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_event("tag_suggestion_later", _params, socket) do
    if suggestion = socket.assigns.tag_suggestion do
      History.snooze(socket.assigns.current_scope.user.me_file.id, suggestion.id, "ads")
    end

    {:noreply, assign(socket, :tag_suggestion, nil)}
  end

  @impl true
  def handle_event("pwa_detected", params, socket) do
    handle_pwa_detection(socket, params)
  end

  def handle_event("referral_code_from_storage", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("toggle_sidebar", %{"state" => state}, socket) do
    js =
      if state == "on" do
        %JS{}
        |> JS.add_class("translate-x-0", to: "#sponster-sidebar")
        |> JS.remove_class("-translate-x-full", to: "#sponster-sidebar")
        |> JS.remove_class("opacity-0 pointer-events-none", to: "#sponster-sidebar-bg")
      else
        %JS{}
        |> JS.remove_class("translate-x-0", to: "#sponster-sidebar")
        |> JS.add_class("-translate-x-full", to: "#sponster-sidebar")
        |> JS.add_class("opacity-0 pointer-events-none", to: "#sponster-sidebar-bg")
      end

    {:noreply, push_event(socket, "js", js)}
  end

  def handle_event("toggle_sidebar", _params, socket) do
    # Handle click-away event
    js =
      %JS{}
      |> JS.remove_class("translate-x-0", to: "#sponster-sidebar")
      |> JS.add_class("-translate-x-full", to: "#sponster-sidebar")
      |> JS.add_class("opacity-0 pointer-events-none", to: "#sponster-sidebar-bg")

    {:noreply, push_event(socket, "js", js)}
  end

  def handle_event("switch_ad_type", %{"type" => ad_type}, socket) do
    {:noreply, assign(socket, :selected_ad_type, ad_type)}
  end

  def handle_event("open_video_ad", %{"offer_id" => offer_id}, socket) do
    offer_id = String.to_integer(offer_id)

    with {offer, _rate} <-
           Enum.find(socket.assigns.video_offers, fn {o, _r} -> o.id == offer_id end),
         true <- Offers.still_available?(offer) do
      {:noreply,
       socket
       |> assign(:current_video_offer, offer)
       |> assign(:show_video_player, true)
       |> assign(:video_watched_complete, false)
       |> assign(:show_replay_button, false)
       |> assign(:show_collection_drawer, false)}
    else
      _ ->
        {:noreply,
         update(socket, :video_offers, &Enum.reject(&1, fn {o, _} -> o.id == offer_id end))}
    end
  end

  def handle_event("close_video_player", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_video_player, false)
     |> assign(:current_video_offer, nil)
     |> assign(:video_watched_complete, false)
     |> assign(:show_replay_button, false)
     |> assign(:show_collection_drawer, false)}
  end

  def handle_event("close_slide_over", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_video_player, false)
     |> assign(:current_video_offer, nil)
     |> assign(:video_watched_complete, false)
     |> assign(:show_replay_button, false)
     |> assign(:video_payment_collected, false)
     |> assign(:show_collection_drawer, false)}
  end

  def handle_event("video_watched_complete", _params, socket) do
    IO.puts("\n\n=== VIDEO WATCHED COMPLETE EVENT RECEIVED ===")
    IO.inspect(System.system_time(:millisecond), label: "Timestamp")
    IO.inspect(socket.assigns.video_payment_collected, label: "Payment Collected")
    IO.inspect(socket.assigns.video_watched_complete, label: "Video Watched Complete (before)")
    IO.inspect(socket.assigns.show_collection_drawer, label: "Show Collection Drawer (before)")

    # Check if this video has already been collected (don't show drawer for replay)
    already_collected =
      socket.assigns.current_video_offer.id in socket.assigns.completed_video_offers

    if already_collected do
      {:noreply, socket}
    else
      socket = assign(socket, :video_watched_complete, true)
      Process.send_after(self(), :show_collection_drawer, 100)
      {:noreply, socket}
    end
  end

  def handle_event("collect_video_payment", %{"offer_id" => offer_id}, socket) do
    IO.puts("=== COLLECT VIDEO PAYMENT EVENT RECEIVED ===")
    IO.inspect(offer_id, label: "Offer ID")

    offer_id = String.to_integer(offer_id)

    case Enum.find(socket.assigns.video_offers, fn {o, _r} -> o.id == offer_id end) do
      nil ->
        IO.puts("ERROR: Offer not found in video_offers list")
        {:noreply, put_flash(socket, :error, "Offer not found")}

      {offer, _rate} ->
        IO.puts("Found offer, creating ad event...")
        user_ip = socket.assigns[:user_ip] || "0.0.0.0"

        case Qlarius.Sponster.Ads.Video.create_video_ad_event(offer, nil, 0, user_ip) do
          {:ok, _ad_event} ->
            IO.puts("✅ Ad event created successfully!")
            completed_ids = [offer_id | socket.assigns.completed_video_offers]
            Process.send_after(self(), :auto_close_drawer, 3000)

            {:noreply,
             socket
             |> assign(:video_watched_complete, false)
             |> assign(:show_replay_button, false)
             |> assign(:video_payment_collected, true)
             |> assign(:completed_video_offers, completed_ids)}

          {:error, reason} ->
            IO.puts("❌ Failed to create ad event")
            IO.inspect(reason, label: "Error reason")
            {:noreply, put_flash(socket, :error, "Failed to collect payment")}
        end
    end
  end

  def handle_event("video_collect_timeout", _params, socket) do
    Process.send_after(self(), :auto_close_drawer, 3000)

    {:noreply,
     socket
     |> assign(:video_watched_complete, false)
     |> assign(:show_replay_button, true)
     |> assign(:show_collection_drawer, true)}
  end

  def handle_event("replay_video", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_replay_button, false)
     |> assign(:video_payment_collected, false)
     |> assign(:show_collection_drawer, false)
     |> assign(:drawer_closing, false)
     |> push_event("replay-video", %{})}
  end

  def handle_event("setup_invite_later", _params, socket) do
    me_file = socket.assigns.current_scope.user.me_file
    SetupInvite.defer(me_file, socket.assigns.current_scope.user)
    {:noreply, assign(socket, :show_setup_invite, false)}
  end

  def handle_event("dismiss_setup_invite", _params, socket) do
    SetupInvite.dismiss(socket.assigns.current_scope.user.me_file.id)
    {:noreply, assign(socket, :show_setup_invite, false)}
  end

  defp assign_setup_invite(socket) do
    scope = socket.assigns.current_scope
    me_file = scope.user.me_file
    assign(socket, :show_setup_invite, SetupInvite.show?(me_file, scope.user))
  end

  @impl true
  def handle_info(:show_collection_drawer, socket) do
    IO.puts("\n=== SHOWING COLLECTION DRAWER ===")
    IO.inspect(System.system_time(:millisecond), label: "Timestamp")
    {:noreply, assign(socket, :show_collection_drawer, true)}
  end

  @impl true
  def handle_info(:auto_close_drawer, socket) do
    socket = assign(socket, :drawer_closing, true)
    Process.send_after(self(), :finish_closing_drawer, 300)
    {:noreply, socket}
  end

  @impl true
  def handle_info(:finish_closing_drawer, socket) do
    {:noreply,
     socket
     |> assign(:video_watched_complete, false)
     |> assign(:show_collection_drawer, false)
     |> assign(:drawer_closing, false)}
  end

  @impl true
  def handle_info(:load_offers, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id
    NewSponsorships.mark_seen(me_file_id)

    active_offers = Offers.list_current_three_tap_offers(me_file_id)
    video_offers = Offers.list_current_video_offers(me_file_id)

    video_offers_with_rate =
      Enum.map(video_offers, fn offer ->
        duration = offer.media_run.media_piece.duration || 1
        rate = Decimal.div(offer.offer_amt || Decimal.new("0"), Decimal.new(duration))
        {offer, rate}
      end)
      |> Enum.sort_by(fn {_offer, rate} -> Decimal.to_float(rate) end, :desc)

    {:noreply,
     socket
     |> assign(:active_offers, active_offers)
     |> assign(:video_offers, video_offers_with_rate)
     |> assign(
       :tag_suggestion,
       if(active_offers == [] and video_offers == [],
         do: TagRecommendations.contextual(me_file_id, "ads")
       )
     )
     |> assign(:loading, false)}
  end

  # Wallet balance / offer stats: `WalletBalanceSyncHooks` (global on_mount).

  @impl true
  def handle_info({:me_file_pending_referral_clicks_updated, pending_clicks_count}, socket) do
    current_scope =
      Map.put(socket.assigns.current_scope, :pending_referral_clicks_count, pending_clicks_count)

    {:noreply, assign(socket, :current_scope, current_scope)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="ads-pwa-detect" phx-hook="HiPagePWADetect">
      <Layouts.mobile
        {assigns}
        slide_over_active={@show_video_player && @current_video_offer}
        slide_over_title={
          (@current_video_offer &&
             @current_video_offer.media_run.media_piece.ad_category.ad_label) || "Video Ad"
        }
        slide_over_show_wallet={true}
      >
        <:slide_over_content>
          <%= if @current_video_offer do %>
            <.video_player
              current_video_offer={@current_video_offer}
              video_payment_collected={@video_payment_collected}
              show_replay_button={@show_replay_button}
            />
          <% end %>
        </:slide_over_content>

        <%!--
          Both panes are always rendered; CSS picks what shows (see `.ads-board`
          in app.css). Phone and medium widths show the selected type, with the
          pill when both exist. Once two 3-tap columns and a video column fit,
          both show side by side and the pill hides.
        --%>
        <div
          id="ads-board"
          class="ads-board"
          data-ad-type={@selected_ad_type}
          data-both={to_string(@show_ad_type_tabs)}
        >
          <div :if={@show_setup_invite} class="mb-4 px-1">
            <SetupInviteBanner.banner id="ads-setup-invite" />
          </div>

          <div :if={@show_ad_type_tabs} class="ads-board__tabs">
            <.ad_type_tabs
              selected_ad_type={@selected_ad_type}
              three_tap_ad_count={@current_scope.three_tap_ad_count || 0}
              video_ad_count={@current_scope.video_ad_count || 0}
            />
          </div>

          <TagSuggestionCard.tag_suggestion_card
            id="ads-tag-suggestion"
            suggestion={@tag_suggestion}
          />

          <div class="ads-board__panes">
            <section class="ads-pane ads-pane--three_tap" aria-label="3-Tap ads">
              <div class="ads-pane__label">
                <h2>3-Tap</h2>
                <span>{@current_scope.three_tap_ad_count || 0}</span>
              </div>
              <%= if !@loading && Enum.empty?(@active_offers) do %>
                <.ads_empty message="No 3-Tap ads available" />
              <% else %>
                <.live_component
                  module={QlariusWeb.ThreeTapStackComponent}
                  id="three-tap-stack"
                  layout="grid"
                  active_offers={@active_offers}
                  user_ip={@user_ip}
                  current_scope={@current_scope}
                  host_uri={@host_uri}
                />
              <% end %>
            </section>

            <section class="ads-pane ads-pane--video" aria-label="Video ads">
              <div class="ads-pane__label">
                <h2>Video</h2>
                <span>{@current_scope.video_ad_count || 0}</span>
              </div>
              <%= if !@loading && Enum.empty?(@video_offers) do %>
                <.ads_empty message="No video ads available" />
              <% else %>
                <.video_offer_list
                  video_offers={@video_offers}
                  completed_video_offers={@completed_video_offers}
                  me_file_id={@current_scope.user.me_file && @current_scope.user.me_file.id}
                  loading={@loading}
                  class="ads-video-list"
                />
              <% end %>
            </section>
          </div>

          <.ads_legend />
        </div>
      </Layouts.mobile>

      <%= if @current_video_offer && @show_video_player do %>
        <.video_collection_drawer
          current_video_offer={@current_video_offer}
          show_collection_drawer={
            @show_collection_drawer &&
              (@video_watched_complete || @video_payment_collected || @show_replay_button)
          }
          video_payment_collected={@video_payment_collected}
          show_replay_button={@show_replay_button}
          closing={@drawer_closing}
          has_bottom_dock={true}
        />
      <% end %>
    </div>
    """
  end

  # The marks on each ad, once, under both lists.
  defp ads_legend(assigns) do
    ~H"""
    <section class="ads-legend" aria-labelledby="ads-legend-title">
      <h2 id="ads-legend-title" class="ads-legend__title">What the marks mean</h2>
      <ul class="ads-legend__list">
        <li class="ads-legend__item">
          <span class="ads-legend__mark">
            <.icon name="hero-map-pin-solid" class="size-5 text-blue-400" />
          </span>
          <span class="ads-legend__label">
            Zip-based
          </span>
        </li>
        <li class="ads-legend__item">
          <span class="ads-legend__mark">
            <span class="offer-indicator-directory offer-indicator-directory--md" aria-hidden="true">
              <span class="offer-indicator-directory__mark">D</span>
            </span>
          </span>
          <span class="ads-legend__label">
            Directory demo ad
          </span>
        </li>
        <li class="ads-legend__item">
          <span class="ads-legend__mark">
            <span
              class="inline-flex size-5 items-center justify-center rounded-full bg-green-600 text-xs font-bold leading-none text-white"
              aria-hidden="true"
            >
              $
            </span>
          </span>
          <span class="ads-legend__label">
            Cashable <span class="ads-legend__note">(post-Beta)</span>
          </span>
        </li>
      </ul>
    </section>
    """
  end

  attr :message, :string, required: true

  # Empty pane: offers follow tags, so point at the Builder.
  defp ads_empty(assigns) do
    ~H"""
    <div class="ads-empty">
      <span class="ads-empty__icon"><.icon name="hero-megaphone" class="h-6 w-6" /></span>
      <p class="ads-empty__text">{@message}</p>
      <.link navigate={~p"/me_file_builder"} class="ads-empty__link">
        Add tags to your MeFile <.icon name="hero-arrow-right" class="h-4 w-4" />
      </.link>
    </div>
    """
  end

  # Standard LiveView terminate callback - parameters not used but required by protocol
  @impl true
  def terminate(_reason, _socket) do
    :ok
  end
end
