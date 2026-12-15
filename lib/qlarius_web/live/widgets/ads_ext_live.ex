defmodule QlariusWeb.Widgets.AdsExtLive do
  @moduledoc """
  Third-party embed surface for the Sponster experience: announcer bar +
  ad/tip drawer in a single bottom-anchored iframe.

  Renders the same shared stack as Qlink pages
  (`QlariusWeb.Components.SponsterPublicPage.sponster_stack/1`) with the
  announcer in `anon_display: :promo` mode for anonymous visitors
  (rotating banners + bouncing coin). The page background is transparent
  (see the `html.embed-document` rule in app.css) so only the fixed bottom stack
  paints inside the host page.

  The embed script (`priv/static/sponster-tipjar-widget-ext-script.js`)
  creates one collapsed bottom iframe. The collapsed height depends on the
  viewer: 80px for anonymous visitors (50px bar + 30px promo/coin
  headroom) and 60px for authed viewers (50px bar + ~10px upward shadow
  headroom). The `SponsterWidgetBridge` hook reports the right
  height to the host page on mount. When the drawer or any modal
  opens/closes, this LV posts `sponster_widget_expand` /
  `sponster_widget_collapse` messages and the script resizes the iframe
  to full viewport height / back to the collapsed height.
  """
  use QlariusWeb, :live_view

  alias Qlarius.Accounts.Users
  alias Qlarius.Onboarding.SetupInvite
  alias Qlarius.Sponster.PromoSequences
  alias Qlarius.Sponster.WidgetServeLogs
  alias QlariusWeb.Components.SetupInviteBanner
  alias QlariusWeb.SponsterRecipientSurface

  import QlariusWeb.Components.AdsComponents
  import QlariusWeb.Components.SponsterPublicPage, only: [sponster_stack: 1]
  import QlariusWeb.InstaTipComponents
  import QlariusWeb.Widgets.UnauthCTA

  on_mount {QlariusWeb.GetUserIP, :assign_ip}

  # `current_scope` is assigned by the `/widgets` live_session
  # (`:mount_current_scope`, uses `assign_new`). Anonymous visitors mount
  # with `current_scope: nil` — the stack renders the promo announcer and
  # the info drawer instead of crashing.
  on_mount {QlariusWeb.UserAuth, :mount_current_scope}

  @impl true
  def mount(params, session, socket) do
    split_code = Map.get(params, "split_code")
    recipient = split_code |> Users.get_recipient_by_split_code() |> PromoSequences.preload()
    promo = PromoSequences.presentation(recipient)

    force_theme =
      Qlarius.Widgets.Theme.for_recipient(
        recipient,
        :ad_strip_theme,
        Map.get(params, "force_theme")
      )

    socket =
      socket
      |> assign(:page_title, "Sponster")
      |> assign(:force_theme, force_theme)
      |> assign(:widget_document_theme, Qlarius.Widgets.Theme.pin(force_theme))
      |> assign(:split_code, split_code)
      |> assign(:promo, promo)
      |> assign(:host_page_url, params["host_url"])
      |> assign(:auth_referral_context, referral_context_for_recipient(recipient))
      |> SponsterRecipientSurface.init_assigns(recipient)
      |> SponsterRecipientSurface.apply_session_resume(session)
      # Attached last so it runs before LogoutModalHooks and can expand the
      # host iframe when Disconnect opens the confirmation overlay.
      |> attach_hook(:ads_ext_logout_modal, :handle_event, &handle_logout_modal_event/3)

    socket =
      if connected?(socket) && socket.assigns.current_scope do
        socket
        |> SponsterRecipientSurface.subscribe()
        |> SponsterRecipientSurface.preload_drawer_offers()
      else
        socket
      end

    socket = assign_setup_invite(socket)

    # The static render also runs mount; logging only the connected mount
    # keeps one row per real load.
    if connected?(socket) && recipient, do: record_serve(socket, recipient, params)

    {:ok, socket}
  end

  defp assign_setup_invite(socket) do
    case socket.assigns[:current_scope] do
      %{user: %{me_file: me_file} = user} ->
        assign(socket, :show_setup_invite, SetupInvite.show?(me_file, user))

      _ ->
        assign(socket, :show_setup_invite, false)
    end
  end

  defp record_serve(socket, recipient, params) do
    user_id =
      case socket.assigns[:current_scope] do
        %{user: %{id: id}} -> id
        _ -> nil
      end

    WidgetServeLogs.record(%{
      recipient_id: recipient.id,
      recipient_split_code: recipient.split_code,
      recipient_referral_code: recipient.referral_code,
      user_id: user_id,
      authed: authed?(socket.assigns[:current_scope]),
      ip_address: socket.assigns[:user_ip],
      user_agent: get_connect_info(socket, :user_agent),
      host_page_url: params["host_url"],
      page_load_id: params["sync_id"]
    })
  end

  @impl true
  def handle_event("setup_invite_later", _params, socket) do
    case socket.assigns[:current_scope] do
      %{user: %{me_file: me_file} = user} ->
        SetupInvite.defer(me_file, user)
        {:noreply, assign(socket, :show_setup_invite, false)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("dismiss_setup_invite", _params, socket) do
    case socket.assigns[:current_scope] do
      %{user: %{me_file: %{id: id}}} ->
        SetupInvite.dismiss(id)
        {:noreply, assign(socket, :show_setup_invite, false)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("confirm_widget_logout", _params, socket) do
    # In-iframe disconnect must not navigate the embed document (that paints
    # a blank full-height AdsExt page over the third-party host). Clear the
    # session via fetch + LiveSocket reconnect — same pattern as AuthFinalize.
    # Without a session cookie the fetch cannot pass CSRF, so a token-backed
    # session is cleared here and the client only drops its token.
    token_session? = QlariusWeb.WidgetSessionHooks.clear_widget_session(socket)

    {:noreply,
     push_event(socket, "qadabra:session-logout", %{
       csrf_token: Plug.CSRFProtection.get_csrf_token(),
       token_session: token_session?
     })}
  end

  def handle_event(event, params, socket) do
    was_expanded = expanded?(socket)

    case SponsterRecipientSurface.handle_event(event, params, socket) do
      {:handled, socket} -> {:noreply, notify_parent_of_resize(socket, was_expanded)}
      :unhandled -> {:noreply, socket}
    end
  end

  # Own Disconnect open/close so iframe resize runs (LogoutModalHooks would
  # `:halt` before this LV's handle_event).
  defp handle_logout_modal_event("show_logout_modal", _params, socket) do
    was_expanded = expanded?(socket)
    socket = assign(socket, :show_logout_modal, true)
    {:halt, notify_parent_of_resize(socket, was_expanded)}
  end

  defp handle_logout_modal_event("cancel_logout", _params, socket) do
    was_expanded = expanded?(socket)
    socket = assign(socket, :show_logout_modal, false)
    {:halt, notify_parent_of_resize(socket, was_expanded)}
  end

  defp handle_logout_modal_event(_event, _params, socket), do: {:cont, socket}

  @impl true
  def handle_info(msg, socket) do
    was_expanded = expanded?(socket)

    case SponsterRecipientSurface.handle_info(msg, socket) do
      {:handled, socket} -> {:noreply, notify_parent_of_resize(socket, was_expanded)}
      :unhandled -> {:noreply, socket}
    end
  end

  # The iframe must be full-height whenever anything beyond the 80px
  # announcer strip is visible: the drawer, or any modal that can outlive
  # a drawer close (video player, tip modals, connect interstitial,
  # AuthSheet).
  defp expanded?(socket) do
    a = socket.assigns

    !!(a[:show_sponster_drawer] || a[:show_video_player] || a[:show_insta_tip_modal] ||
         a[:show_insta_tip_thanks_modal] || a[:show_connect_modal] || a[:show_auth_sheet] ||
         a[:show_logout_modal])
  end

  # Tell the embed script to grow/shrink the iframe when the expanded
  # state flips. The `PostMessage` hook forwards this to `window.parent`.
  defp notify_parent_of_resize(socket, was_expanded) do
    expanded = expanded?(socket)

    if expanded != was_expanded do
      push_event(socket, "send-post-message", %{
        type: if(expanded, do: "sponster_widget_expand", else: "sponster_widget_collapse")
      })
    else
      socket
    end
  end

  # Whether the in-place AuthSheet should be rendered on this mount.
  # Standalone widget surface — governed by the `:on_widget_standalone`
  # flag, same as `InstaTipWidgetLive`. Anonymous visitors only.
  def auth_sheet_enabled?(assigns) do
    anonymous? =
      is_nil(assigns[:current_scope]) or is_nil(assigns[:current_scope].true_user)

    flag_on? =
      Application.get_env(:qlarius, :auth_sheet, [])
      |> Keyword.get(:on_widget_standalone, false)

    flag_on? and anonymous?
  end

  # The coin layer is 80px. Taller artwork needs a taller collapsed iframe.
  # During intro_onboard, authed viewers need 108px (50px bar + 58px peek stage)
  # so speech-bubble callouts glide cleanly above the bar without clipping.
  defp collapsed_height(true, _height, true), do: "108"
  defp collapsed_height(true, _height, false), do: "60"

  defp collapsed_height(false, height, _intro?) when is_integer(height) do
    height |> max(80) |> Integer.to_string()
  end

  defp collapsed_height(false, _height, _intro?), do: "80"

  @impl true
  def render(assigns) do
    assigns =
      assign(
        assigns,
        :intro_onboard_visible,
        SponsterRecipientSurface.intro_onboard_visible?(assigns)
      )

    ~H"""
    <%!-- Embed root: fills the host iframe so the announcer can use
         absolute positioning (see `.sponster-embed-root` in app.css).
         Collapsed height: 60px authed (108px during intro_onboard), 80px anon (promo/coin). --%>
    <div class="sponster-embed-root">
      <div
        id="ads-ext-postmessage-bridge"
        phx-hook="SponsterWidgetBridge"
        data-collapsed-height={
          collapsed_height(authed?(@current_scope), @promo.max_height, @intro_onboard_visible)
        }
        class="hidden"
        aria-hidden="true"
      >
      </div>

      <%= if @surface_fallback == :essentials do %>
        <p class="px-4 py-2 text-sm text-base-content">
          No ads are ready. Essentials is the next step, and this page stays here.
        </p>
      <% end %>
      <%= if @surface_fallback == :publisher do %>
        <p class="px-4 py-2 text-sm text-base-content">
          No ads are ready. You are back on this page.
        </p>
      <% end %>
      <%= if @show_sponster_drawer && @show_setup_invite do %>
        <div class="px-3 pb-2 pt-3">
          <SetupInviteBanner.banner id="drawer-setup-invite" compact={true} />
        </div>
      <% end %>
      <%= if @recipient do %>
        <% widget_on_click =
          if auth_sheet_enabled?(assigns),
            do: Phoenix.LiveView.JS.push("open_auth_sheet", value: %{brand: "sponster"}),
            else: nil %>

        <.sponster_stack
          recipient={@recipient}
          info_context={:default}
          current_scope={@current_scope}
          show_sponster_drawer={@show_sponster_drawer}
          intro_onboard={@intro_onboard_visible}
          show_split_drawer={@show_split_drawer}
          show_split_reminder={@show_split_reminder}
          sponster_disclaimer_dock_visible={@sponster_disclaimer_dock_visible}
          loading_offers={@loading_offers}
          active_offers={@active_offers}
          offers_refresh_gen={@offers_refresh_gen}
          video_offers={@video_offers}
          completed_video_offers={@completed_video_offers}
          selected_ad_type={@selected_ad_type}
          show_ad_type_tabs={@show_ad_type_tabs}
          host_uri={@host_uri}
          me_file_sponsorship_url={@me_file_sponsorship_url}
          settings_notifications_url={@settings_notifications_url}
          user_ip={assigns[:user_ip] || "0.0.0.0"}
          on_auth_click={widget_on_click}
          connect_link_target="_top"
          announcer_id_prefix="ads-ext"
          split_panel_id="ads-ext-split-settings-panel"
          announcer_anon_display={:promo}
          promo_wide_slides={@promo.wide}
          promo_narrow_slides={@promo.narrow}
          promo_max_height={@promo.max_height}
          promo_bounce_url={@promo.bounce_url}
        />

        <%!-- Video Player Modal --%>
        <%= if @show_video_player && @current_video_offer do %>
          <% video_modal_enter =
            Phoenix.LiveView.JS.transition(
              {"transition-opacity ease-out duration-200", "opacity-0", "opacity-100"},
              time: 200
            )
            |> Phoenix.LiveView.JS.transition(
              {"transition ease-out duration-300", "opacity-0 scale-95", "opacity-100 scale-100"},
              to: "#video-player-content",
              time: 300
            ) %>
          <% video_modal_leave =
            Phoenix.LiveView.JS.hide(
              transition: {"transition-opacity ease-in duration-200", "opacity-100", "opacity-0"},
              time: 200
            )
            |> Phoenix.LiveView.JS.hide(
              to: "#video-player-content",
              transition:
                {"transition ease-in duration-200", "opacity-100 scale-100", "opacity-0 scale-95"},
              time: 200
            ) %>
          <div
            id="video-player-modal"
            class="fixed inset-0 z-[70] bg-black/60 backdrop-blur-sm flex justify-center max-md:items-end md:items-center md:p-6"
            phx-click="close_video_player"
            phx-mounted={video_modal_enter}
            phx-remove={video_modal_leave}
          >
            <div
              id="video-player-content"
              class={"relative flex w-full max-w-2xl max-h-[90vh] flex-col overflow-hidden bg-base-100 shadow-2xl #{modal_sheet_panel_radius_class()}"}
              phx-click={%Phoenix.LiveView.JS{}}
            >
              <div class="flex items-start justify-between gap-3 border-b border-base-300 px-6 pt-5 pb-4">
                <div class="min-w-0">
                  <div class="text-2xl font-bold leading-none text-sponster-600 dark:text-sponster-400">
                    +{QlariusWeb.Money.format_usd(@current_video_offer.offer_amt)}
                  </div>
                  <p
                    class="mt-1.5 truncate text-sm text-base-content/60"
                    title={@current_video_offer.media_run.media_piece.ad_category.ad_label}
                  >
                    {@current_video_offer.media_run.media_piece.ad_category.ad_label}
                  </p>
                </div>
                <button
                  phx-click="close_video_player"
                  type="button"
                  class="btn btn-circle btn-sm btn-ghost shrink-0 outline-none focus:outline-none focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content/35"
                  aria-label="Close video player"
                >
                  <.icon name="hero-x-mark" class="w-5 h-5" />
                </button>
              </div>

              <div class="overflow-y-auto px-6 pt-5 pb-3">
                <.video_player
                  current_video_offer={@current_video_offer}
                  video_payment_collected={@video_payment_collected}
                  show_replay_button={@show_replay_button}
                />
              </div>
            </div>
          </div>
        <% end %>

        <%!-- Video Collection Drawer --%>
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
            has_bottom_dock={false}
            z_class="z-[70]"
          />
        <% end %>

        <%!-- InstaTip Modals --%>
        <%= if @current_scope do %>
          <% tip_recipient = @insta_tip_recipient || @recipient %>
          <.insta_tip_modal
            show={@show_insta_tip_modal}
            recipient_name={(tip_recipient && tip_recipient.name) || "Recipient"}
            recipient_id={tip_recipient && tip_recipient.id}
            amount={@insta_tip_amount || Decimal.new("0.00")}
            requested_amount={assigns[:insta_tip_requested_amount]}
            current_balance={@current_scope.wallet_balance}
            notice={assigns[:insta_tip_notice]}
          />

          <.insta_tip_thanks_modal
            show={@show_insta_tip_thanks_modal}
            recipient_name={@insta_tip_thanks_recipient || "Recipient"}
            amount={@insta_tip_thanks_amount || Decimal.new("0.00")}
          />
        <% end %>

        <%!-- Connect-wallet interstitial for anonymous wallet-required taps. --%>
        <.connect_wallet_modal
          show={@show_connect_modal}
          scope={@current_scope}
          connect_brand={:sponster}
          on_click={widget_on_click}
        />

        <%!-- In-place AuthSheet (`:on_widget_standalone` flag). --%>
        <%= if auth_sheet_enabled?(assigns) do %>
          <.live_component
            module={QlariusWeb.Components.AuthSheet}
            id="ads-ext-auth-sheet"
            show={@show_auth_sheet}
            surface={:on_widget_standalone}
            intro_context={:publisher}
            iframe_hint={true}
            referral_context={@auth_referral_context}
            client_ip={assigns[:user_ip] || "0.0.0.0"}
            connect_brand={:sponster}
            resume={assigns[:surface_resume]}
            content_origin_url={@host_page_url}
            on_cancel={Phoenix.LiveView.JS.push("close_auth_sheet")}
          />
        <% end %>

        <%!--
          Disconnect confirmation. Use absolute (not CoreComponents modal /
          position:fixed) so the dialog is not clipped by
          `.sponster-embed-root { overflow: hidden }`. Confirm clears the
          session in-place + LiveSocket reconnect (no host navigation).
        --%>
        <%= if @current_scope && @show_logout_modal do %>
          <div
            id="ads-ext-logout-modal"
            class="absolute inset-0 z-[150] flex items-center justify-center bg-black/50 p-4"
            role="dialog"
            aria-modal="true"
            aria-labelledby="ads-ext-logout-title"
            phx-window-keydown={JS.push("cancel_logout")}
            phx-key="Escape"
          >
            <div class="w-[min(100%,28rem)] overflow-hidden rounded-box modal-widget-frame shadow-2xl">
              <div class="bg-base-200 px-6 py-4 rounded-t-box">
                <h3 id="ads-ext-logout-title" class="font-bold text-lg">Disconnect</h3>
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
                <div class="modal-action">
                  <button
                    type="button"
                    class="btn btn-ghost outline-none focus:outline-none focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content/35"
                    phx-click="cancel_logout"
                  >
                    Cancel
                  </button>
                  <button
                    type="button"
                    phx-click="confirm_widget_logout"
                    class="btn btn-error outline-none focus:outline-none focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-error-content/50"
                  >
                    Disconnect
                  </button>
                </div>
              </div>
            </div>
          </div>
        <% end %>
      <% end %>
    </div>
    """
  end

  defp referral_context_for_recipient(nil), do: Qlarius.Referrals.Context.none()

  defp referral_context_for_recipient(recipient) do
    code = recipient.referral_code || recipient.split_code
    Qlarius.Referrals.Context.from_url(code) || Qlarius.Referrals.Context.none()
  end
end
