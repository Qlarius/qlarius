defmodule QlariusWeb.SponsterRecipientSurface do
  import Phoenix.Component, only: [assign: 3, update: 3]
  import Phoenix.LiveView, only: [put_flash: 3, push_event: 3]

  alias Qlarius.Accounts.Scope
  alias Qlarius.Onboarding.IntroOnboard
  alias Qlarius.Sponster.Ads.PublisherCredit
  alias Qlarius.Sponster.Offers
  alias Qlarius.Sponster.Recipients
  alias Qlarius.Wallets
  alias Qlarius.YouData.MeFiles.MeFile
  alias QlariusWeb.WalletBalanceSync

  import QlariusWeb.Widgets.UnauthCTA, only: [authed?: 1]

  @sponster_drawer_slide_ms 300
  @sponster_disclaimer_peek_pause_after_drawer_ms 650
  @disclaimer_dock_expand_ms 500
  @disclaimer_dock_hold_visible_ms 4000

  @sponster_events ~w(
    toggle_sponster_drawer
    close_sponster_drawer
    toggle_split_drawer
    initiate_insta_tip
    confirm_insta_tip
    cancel_insta_tip
    close-insta-tip-modal
    close-insta-tip-thanks-modal
    close-connect-modal
    open-connect-modal
    open_auth_sheet
    close_auth_sheet
    open-sponster-drawer
    switch_ad_type
    open_video_ad
    close_video_player
    video_watched_complete
    collect_video_payment
    video_collect_timeout
    replay_video
    daily-gift
    set_split
    split_reminder_dismiss
    refresh_offers
    pause_intro_onboard
  )

  @doc "Split pct applied to ad collections; 0 on Tiqit (tip-only) pages."
  def ad_event_split_amount(socket) do
    if socket.assigns[:tip_only?] do
      0
    else
      (socket.assigns.current_scope.user.me_file &&
         socket.assigns.current_scope.user.me_file.split_amount) || 0
    end
  end

  def init_assigns(socket, recipient, opts \\ []) do
    tip_only? = Keyword.get(opts, :tip_only?, false)

    host_uri =
      case socket.host_uri do
        %URI{host: host} = uri when is_binary(host) -> uri
        _ -> URI.parse("https://qadabra.app")
      end

    me_file_sponsorship_url = Qlarius.Qlink.Urls.me_file_url_for_sponsorship(host_uri)

    settings_notifications_url =
      Qlarius.Qlink.Urls.settings_notifications_url_for_sponsorship(host_uri)

    socket
    |> assign(:recipient, recipient)
    |> assign(:tip_only?, tip_only?)
    |> assign(:show_sponster_drawer, false)
    |> assign(:selected_ad_type, "three_tap")
    |> assign(:active_offers, [])
    |> assign(:video_offers, [])
    |> assign(:loading_offers, false)
    |> assign(:offers_loaded?, false)
    |> assign(:offers_load_ref, nil)
    |> assign(:offers_refresh_gen, 0)
    |> assign(:show_video_player, false)
    |> assign(:current_video_offer, nil)
    |> assign(:video_watched_complete, false)
    |> assign(:show_replay_button, false)
    |> assign(:video_payment_collected, false)
    |> assign(:completed_video_offers, [])
    |> assign(:show_collection_drawer, false)
    |> assign(:drawer_closing, false)
    |> assign(:show_insta_tip_modal, false)
    |> assign(:insta_tip_amount, nil)
    |> assign(:insta_tip_requested_amount, nil)
    |> assign(:insta_tip_recipient, nil)
    |> assign(:insta_tip_notice, nil)
    |> assign(:show_insta_tip_thanks_modal, false)
    |> assign(:insta_tip_thanks_amount, nil)
    |> assign(:insta_tip_thanks_recipient, nil)
    |> assign(:current_balance, get_current_balance(socket))
    |> assign(:show_ad_type_tabs, false)
    |> assign(:show_split_drawer, false)
    |> assign(:show_split_reminder, false)
    |> assign(:sponster_disclaimer_dock_visible, false)
    |> assign(:sponster_disclaimer_dock_gen, 0)
    |> assign(:host_uri, host_uri)
    |> assign(:me_file_sponsorship_url, me_file_sponsorship_url)
    |> assign(:settings_notifications_url, settings_notifications_url)
    |> assign(:show_connect_modal, false)
    |> assign(:connect_modal_brand, :tiqit)
    |> assign(:show_auth_sheet, false)
    |> assign(:auth_sheet_connect_brand, :qadabra)
    |> assign(:intro_onboard_active, IntroOnboard.active?(socket.assigns[:current_scope]))
    |> assign(:intro_onboard_paused, false)
    |> assign(:surface_resume, nil)
    |> assign(:surface_resume_ticket, nil)
    |> assign(:surface_fallback, nil)
    |> assign(:surface_resume_applied, false)
  end

  @doc """
  Returns true when the announcer bar should run the `intro_onboard` peeking
  callout loop on the current surface.
  """
  def intro_onboard_visible?(assigns) when is_map(assigns) do
    scope = assigns[:current_scope]
    authed? = not is_nil(scope) and not is_nil(Map.get(scope, :user))

    authed? and
      assigns[:intro_onboard_active] == true and
      assigns[:intro_onboard_paused] != true and
      assigns[:show_sponster_drawer] != true and
      assigns[:show_auth_sheet] != true and
      assigns[:show_connect_modal] != true and
      assigns[:show_insta_tip_modal] != true and
      assigns[:show_insta_tip_thanks_modal] != true and
      assigns[:show_video_player] != true and
      has_any_intro_beat?(scope)
  end

  def intro_onboard_visible?(_), do: false

  defp has_any_intro_beat?(scope) do
    funds_positive?(Map.get(scope, :wallet_balance)) or
      ads_positive?(Map.get(scope, :ads_count), Map.get(scope, :offered_amount))
  end

  defp funds_positive?(%Decimal{} = balance), do: Decimal.gt?(balance, Decimal.new(0))
  defp funds_positive?(balance) when is_number(balance), do: balance > 0
  defp funds_positive?(_), do: false

  defp ads_positive?(ads_count, offered_amount) when is_integer(ads_count) and ads_count > 0 do
    case offered_amount do
      %Decimal{} = amt -> Decimal.gt?(amt, Decimal.new(0))
      amt when is_number(amt) -> amt > 0
      nil -> true
      _ -> false
    end
  end

  defp ads_positive?(_, _), do: false

  def apply_session_resume(socket, session) when is_map(session) do
    ticket = session["qadabra_resume"] || session[:qadabra_resume]
    resume = Qlarius.Accounts.SurfaceDraft.peek_resume(ticket)

    socket
    |> assign(:surface_resume_ticket, if(is_binary(resume), do: ticket))
    |> assign(:surface_resume, resume)
  end

  def apply_session_resume(socket, _), do: socket

  def restore_saved_action(socket) do
    if socket.assigns[:surface_resume_applied] do
      socket
    else
      case Qlarius.Accounts.SurfaceDraft.decode(socket.assigns[:surface_resume]) do
        {:tip, recipient_id, amount} ->
          if match?(%{id: ^recipient_id}, socket.assigns[:recipient]) and
               claim_resume_ticket?(socket) do
            socket
            |> assign(:surface_resume_applied, true)
            |> assign(:surface_resume_ticket, nil)
            |> restore_tip(recipient_id, amount)
          else
            socket
          end

        {:drawer, recipient_id} ->
          if socket.assigns[:offers_loaded?] and
               match?(%{id: ^recipient_id}, socket.assigns[:recipient]) and
               claim_resume_ticket?(socket) do
            socket
            |> assign(:surface_resume_applied, true)
            |> assign(:surface_resume_ticket, nil)
            |> restore_drawer(recipient_id)
          else
            socket
          end

        _ ->
          socket
      end
    end
  end

  defp claim_resume_ticket?(socket) do
    ticket = socket.assigns[:surface_resume_ticket]

    cond do
      not is_binary(ticket) ->
        false

      Phoenix.LiveView.connected?(socket) ->
        match?({:ok, _}, Qlarius.Accounts.SurfaceDraft.consume_resume(ticket))

      true ->
        is_binary(Qlarius.Accounts.SurfaceDraft.peek_resume(ticket))
    end
  end

  def restore_tip(socket, recipient_id, amount) do
    recipient = socket.assigns[:recipient]
    user = socket.assigns[:current_scope] && socket.assigns.current_scope.user
    user = user && Qlarius.Repo.preload(user, :me_file)

    if (match?(%{id: ^recipient_id}, recipient) and user) && user.me_file do
      offer = Qlarius.Wallets.tip_offer(user.me_file, amount)
      step = Qlarius.Accounts.SurfaceDraft.tip_step(offer)

      socket
      |> assign(:show_insta_tip_modal, true)
      |> assign(:insta_tip_requested_amount, offer.requested)
      |> assign(:insta_tip_amount, offer.allowed)
      |> assign(:insta_tip_recipient, recipient)
      |> assign(:insta_tip_notice, insta_tip_offer_notice(offer))
      |> assign(:current_balance, offer.wallet)
      |> assign(:surface_fallback, if(step.ads?, do: :ads))
    else
      socket
    end
  end

  def restore_drawer(socket, recipient_id) do
    recipient = socket.assigns[:recipient]
    offers = List.wrap(socket.assigns[:active_offers]) ++ List.wrap(socket.assigns[:video_offers])

    cond do
      not match?(%{id: ^recipient_id}, recipient) ->
        socket

      offers != [] ->
        open_drawer(socket)

      essentials_open?(socket) ->
        assign(socket, :surface_fallback, :essentials)

      true ->
        assign(socket, :surface_fallback, :publisher)
    end
  end

  def subscribe(socket) do
    socket = WalletBalanceSync.subscribe(socket)

    if topic = socket.assigns[:sponster_user_topic] do
      Phoenix.PubSub.unsubscribe(Qlarius.PubSub, topic)
    end

    case socket.assigns[:current_scope] do
      %{user: %{id: user_id}} when is_integer(user_id) ->
        topic = "user:#{user_id}"
        Phoenix.PubSub.subscribe(Qlarius.PubSub, topic)
        assign(socket, :sponster_user_topic, topic)

      _ ->
        assign(socket, :sponster_user_topic, nil)
    end
  end

  @doc "Opens the Sponster ad drawer if not already open (Qlink / Tiqit parent pages)."
  def open_drawer(socket) do
    if socket.assigns.show_sponster_drawer do
      socket
    else
      ensure_sponster_drawer_open(socket)
    end
  end

  def handle_event(event, params, socket) when event in @sponster_events do
    {:handled, do_handle_event(event, params, socket)}
  end

  def handle_event(_event, _params, _socket), do: :unhandled

  def handle_info({:open_auth_sheet, brand}, socket) do
    {:handled, open_auth_sheet(socket, brand)}
  end

  def handle_info(:open_sponster_drawer_from_embed, socket) do
    {:handled, open_drawer(socket)}
  end

  def handle_info(:show_collection_drawer, socket) do
    {:handled, assign(socket, :show_collection_drawer, true)}
  end

  def handle_info(:auto_close_drawer, socket) do
    socket = assign(socket, :drawer_closing, true)
    Process.send_after(self(), :finish_closing_drawer, 300)
    {:handled, socket}
  end

  def handle_info(:finish_closing_drawer, socket) do
    {:handled,
     socket
     |> assign(:video_watched_complete, false)
     |> assign(:show_collection_drawer, false)
     |> assign(:drawer_closing, false)}
  end

  def handle_info({:sponster_disclaimer_dock_show, gen}, socket) do
    if socket.assigns[:sponster_disclaimer_dock_gen] == gen &&
         socket.assigns[:show_sponster_drawer] do
      {:handled, assign(socket, :sponster_disclaimer_dock_visible, true)}
    else
      {:handled, socket}
    end
  end

  def handle_info({:sponster_disclaimer_dock_hide, gen}, socket) do
    if socket.assigns[:sponster_disclaimer_dock_gen] == gen do
      {:handled, assign(socket, :sponster_disclaimer_dock_visible, false)}
    else
      {:handled, socket}
    end
  end

  def handle_info(:show_split_reminder, socket) do
    if socket.assigns[:tip_only?] do
      {:handled, socket}
    else
      Process.send_after(self(), :split_reminder_auto_hide, 5000)
      {:handled, assign(socket, :show_split_reminder, true)}
    end
  end

  def handle_info(:split_reminder_auto_hide, socket) do
    if socket.assigns[:tip_only?] do
      {:handled, socket}
    else
      me_file = socket.assigns.current_scope.user.me_file

      socket =
        if me_file && socket.assigns.show_split_reminder do
          case MeFile.increment_split_reminder_shown(me_file) do
            {:ok, updated} ->
              current_scope =
                Map.put(
                  socket.assigns.current_scope,
                  :user,
                  Map.put(socket.assigns.current_scope.user, :me_file, updated)
                )

              socket
              |> assign(:current_scope, current_scope)
              |> assign(:show_split_reminder, false)

            {:error, _} ->
              assign(socket, :show_split_reminder, false)
          end
        else
          assign(socket, :show_split_reminder, false)
        end

      {:handled, socket}
    end
  end

  def handle_info({:me_file_pending_referral_clicks_updated, _count}, socket) do
    {:handled, socket}
  end

  def handle_info(:refresh_offers, socket) do
    socket =
      case socket.assigns[:current_scope] do
        %{user: %{me_file: %{id: me_file_id}}} when is_integer(me_file_id) ->
          Offers.refresh_statuses_for_me_file(me_file_id)

          socket
          |> assign(
            :offers_refresh_gen,
            (socket.assigns[:offers_refresh_gen] || 0) + 1
          )
          |> load_offers(preserve_selected_ad_type: true)
          |> WalletBalanceSync.refresh_scope_stats()

        _ ->
          assign(socket, :loading_offers, false)
      end

    {:handled, socket}
  end

  # The widget starts this fetch on connect. A click that arrives first opens
  # the drawer immediately; this message fills the list when the query returns.
  def handle_info({:drawer_offers_loaded, token, result}, socket) do
    if socket.assigns[:offers_load_ref] == token do
      socket =
        case result do
          {:ok, payload} ->
            apply_offer_payload(socket, payload, [])

          _ ->
            socket
            |> assign(:offers_load_ref, nil)
            |> assign(:loading_offers, false)
        end

      {:handled, socket}
    else
      :unhandled
    end
  end

  def handle_info(_msg, _socket), do: :unhandled

  defp do_handle_event("pause_intro_onboard", _params, socket) do
    assign(socket, :intro_onboard_paused, true)
  end

  defp do_handle_event("toggle_sponster_drawer", _params, socket) do
    if socket.assigns.show_sponster_drawer do
      socket
      |> assign(:show_sponster_drawer, false)
      |> assign(:show_split_reminder, false)
      |> assign(:sponster_disclaimer_dock_visible, false)
      |> assign(:surface_resume, nil)
      |> assign(:surface_resume_ticket, nil)
      |> bump_sponster_disclaimer_dock_gen()
      |> request_offers_refresh()
    else
      ensure_sponster_drawer_open(socket)
    end
  end

  defp do_handle_event("close_sponster_drawer", _params, socket) do
    socket
    |> assign(:show_sponster_drawer, false)
    |> assign(:show_split_drawer, false)
    |> assign(:show_split_reminder, false)
    |> assign(:sponster_disclaimer_dock_visible, false)
    |> assign(:surface_resume, nil)
    |> assign(:surface_resume_ticket, nil)
    |> bump_sponster_disclaimer_dock_gen()
    |> request_offers_refresh()
  end

  defp do_handle_event("toggle_split_drawer", _params, socket) do
    will_open = !socket.assigns.show_split_drawer

    socket
    |> assign(:show_split_drawer, will_open)
    |> assign(:show_split_reminder, false)
    |> then(fn s ->
      if will_open && !s.assigns.show_sponster_drawer do
        s = ensure_offers_loading(s)

        s
        |> assign(:show_sponster_drawer, true)
        |> maybe_schedule_disclaimer_dock_peek()
      else
        s
      end
    end)
  end

  defp do_handle_event("split_reminder_dismiss", _params, socket) do
    if socket.assigns[:tip_only?] do
      assign(socket, :show_split_reminder, false)
    else
      me_file = socket.assigns.current_scope.user.me_file

      if me_file do
        case MeFile.dismiss_split_reminder_forever(me_file) do
          {:ok, updated} ->
            current_scope =
              Map.put(
                socket.assigns.current_scope,
                :user,
                Map.put(socket.assigns.current_scope.user, :me_file, updated)
              )

            socket
            |> assign(:current_scope, current_scope)
            |> assign(:show_split_reminder, false)

          {:error, _} ->
            assign(socket, :show_split_reminder, false)
        end
      else
        assign(socket, :show_split_reminder, false)
      end
    end
  end

  defp do_handle_event("set_split", %{"split" => split}, socket) do
    if socket.assigns[:tip_only?] do
      socket
    else
      split_amount = String.to_integer(split)
      me_file = socket.assigns.current_scope.user.me_file

      case MeFile.update_me_file_split_amount(me_file, split_amount) do
        {:ok, updated_me_file} ->
          current_scope =
            Map.put(
              socket.assigns.current_scope,
              :user,
              Map.put(socket.assigns.current_scope.user, :me_file, updated_me_file)
            )

          assign(socket, :current_scope, current_scope)

        {:error, _changeset} ->
          put_flash(socket, :error, "Failed to update split amount")
      end
    end
  end

  defp do_handle_event("refresh_offers", _params, socket) do
    send(self(), :refresh_offers)

    assign(socket, :loading_offers, true)
  end

  defp do_handle_event("switch_ad_type", %{"type" => ad_type}, socket) do
    assign(socket, :selected_ad_type, ad_type)
  end

  defp do_handle_event("open_video_ad", %{"offer_id" => offer_id}, socket) do
    offer_id = String.to_integer(offer_id)

    with {offer, _rate} <-
           Enum.find(socket.assigns.video_offers, fn {o, _r} -> o.id == offer_id end),
         true <- Offers.still_available?(offer) do
      socket
      |> assign(:current_video_offer, offer)
      |> assign(:show_video_player, true)
      |> assign(:video_watched_complete, false)
      |> assign(:show_replay_button, false)
      |> assign(:show_collection_drawer, false)
    else
      _ ->
        update(socket, :video_offers, &Enum.reject(&1, fn {o, _} -> o.id == offer_id end))
    end
  end

  defp do_handle_event("close_video_player", _params, socket) do
    socket
    |> assign(:show_video_player, false)
    |> assign(:current_video_offer, nil)
    |> assign(:video_watched_complete, false)
    |> assign(:show_replay_button, false)
    |> assign(:video_payment_collected, false)
    |> assign(:show_collection_drawer, false)
  end

  defp do_handle_event("video_watched_complete", _params, socket) do
    already_collected =
      socket.assigns.current_video_offer.id in socket.assigns.completed_video_offers

    if already_collected do
      socket
    else
      socket = assign(socket, :video_watched_complete, true)
      Process.send_after(self(), :show_collection_drawer, 100)
      socket
    end
  end

  defp do_handle_event("collect_video_payment", %{"offer_id" => offer_id}, socket) do
    offer_id = String.to_integer(offer_id)

    case Enum.find(socket.assigns.video_offers, fn {o, _r} -> o.id == offer_id end) do
      nil ->
        put_flash(socket, :error, "Offer not found")

      {offer, _rate} ->
        recipient =
          PublisherCredit.host(socket.assigns.recipient, tip_only?: socket.assigns[:tip_only?])

        split_amount = ad_event_split_amount(socket)
        user_ip = socket.assigns[:user_ip] || "0.0.0.0"

        case Qlarius.Sponster.Ads.Video.create_video_ad_event(
               offer,
               recipient,
               split_amount,
               user_ip
             ) do
          {:ok, _ad_event} ->
            completed_ids = [offer_id | socket.assigns.completed_video_offers]
            Process.send_after(self(), :auto_close_drawer, 3000)

            socket
            |> assign(:video_watched_complete, false)
            |> assign(:show_replay_button, false)
            |> assign(:video_payment_collected, true)
            |> assign(:completed_video_offers, completed_ids)
            |> assign(:intro_onboard_active, false)
            |> assign(:intro_onboard_paused, true)

          {:error, _reason} ->
            put_flash(socket, :error, "Failed to collect payment")
        end
    end
  end

  defp do_handle_event("video_collect_timeout", _params, socket) do
    Process.send_after(self(), :auto_close_drawer, 3000)

    socket
    |> assign(:video_watched_complete, false)
    |> assign(:show_replay_button, true)
    |> assign(:show_collection_drawer, true)
  end

  defp do_handle_event("replay_video", _params, socket) do
    socket
    |> assign(:show_replay_button, false)
    |> assign(:video_payment_collected, false)
    |> assign(:show_collection_drawer, false)
    |> assign(:drawer_closing, false)
    |> push_event("replay-video", %{})
  end

  defp do_handle_event("close-connect-modal", _params, socket) do
    assign(socket, :show_connect_modal, false)
  end

  defp do_handle_event("open-connect-modal", params, socket) do
    brand = normalize_auth_sheet_connect_brand(params["brand"])

    socket
    |> assign(:connect_modal_brand, brand)
    |> assign(:show_connect_modal, true)
  end

  defp do_handle_event("open_auth_sheet", params, socket) do
    brand = normalize_auth_sheet_connect_brand(params["brand"])
    open_auth_sheet(socket, brand)
  end

  defp do_handle_event("close_auth_sheet", _params, socket) do
    socket
    |> assign(:show_auth_sheet, false)
    |> assign(:auth_sheet_connect_brand, :qadabra)
  end

  defp do_handle_event("open-sponster-drawer", _params, socket) do
    open_drawer(socket)
  end

  defp do_handle_event("daily-gift", _params, socket) do
    if authed?(socket.assigns.current_scope) do
      user = socket.assigns.current_scope.user

      case Wallets.claim_daily_gift(user) do
        {:ok, :credited} ->
          new_balance = Wallets.get_user_current_balance(user)
          WalletBalanceSync.broadcast_balance_change(user, new_balance)
          current_scope = Map.put(socket.assigns.current_scope, :wallet_balance, new_balance)

          socket
          |> assign(:current_scope, current_scope)
          |> assign(:current_balance, new_balance)
          |> assign(:daily_gift_available?, false)
          |> WalletBalanceSync.forward_to_inline_embed(:update_balance)

        {:error, :cooldown} ->
          socket
          |> put_flash(
            :error,
            "You already claimed your daily gift. Try again 24 hours after your last claim."
          )
          |> assign(:daily_gift_available?, false)

        {:error, _} ->
          put_flash(
            socket,
            :error,
            "Could not apply daily gift. Please try again."
          )
      end
    else
      assign(socket, :show_connect_modal, true)
    end
  end

  defp do_handle_event("initiate_insta_tip", params, socket) do
    if authed?(socket.assigns.current_scope) do
      requested = Decimal.new(to_string(params["amount"]))
      user = socket.assigns.current_scope.user
      recipient_id = params["recipient-id"] || params["recipient_id"]

      tip_recipient =
        if recipient_id do
          Recipients.get_recipient!(String.to_integer(recipient_id))
        else
          socket.assigns.recipient
        end

      offer = Wallets.tip_offer(user.me_file, requested)

      socket
      |> assign(:insta_tip_requested_amount, offer.requested)
      |> assign(:insta_tip_amount, offer.allowed)
      |> assign(:insta_tip_recipient, tip_recipient)
      |> assign(:show_insta_tip_modal, true)
      |> assign(:insta_tip_notice, insta_tip_offer_notice(offer))
      |> assign(:current_balance, offer.wallet)
    else
      recipient_id = params["recipient-id"] || params["recipient_id"] || recipient_id(socket)

      resume =
        Qlarius.Accounts.SurfaceDraft.encode(:tip, parse_id(recipient_id), params["amount"])

      socket
      |> assign(:show_connect_modal, true)
      |> assign(:surface_resume, resume || socket.assigns[:surface_resume])
    end
  end

  defp do_handle_event("confirm_insta_tip", params, socket) do
    amount = Decimal.new(params["amount"])
    user = socket.assigns.current_scope.user
    recipient_id = params["recipient-id"] || params["recipient_id"]

    recipient =
      if recipient_id do
        Recipients.get_recipient!(String.to_integer(recipient_id))
      else
        socket.assigns[:insta_tip_recipient] || socket.assigns.recipient
      end

    case Wallets.create_insta_tip_request(user, recipient, amount, user) do
      {:ok, _ledger_event} ->
        scope = socket.assigns.current_scope
        zero = Decimal.new("0.00")
        new_spendable = Decimal.sub(scope.wallet_balance || zero, amount)
        new_tippable = Decimal.max(Decimal.sub(scope.available_to_tip || zero, amount), zero)

        current_scope = Scope.put_wallet(scope, new_spendable, new_tippable)

        socket
        |> assign(:current_scope, current_scope)
        |> assign(:current_balance, new_spendable)
        |> WalletBalanceSync.forward_to_inline_embed(:update_balance)
        |> assign(:show_insta_tip_modal, false)
        |> assign(:insta_tip_amount, nil)
        |> assign(:insta_tip_requested_amount, nil)
        |> assign(:insta_tip_recipient, nil)
        |> assign(:insta_tip_notice, nil)
        |> assign(:show_insta_tip_thanks_modal, true)
        |> assign(:insta_tip_thanks_amount, amount)
        |> assign(
          :insta_tip_thanks_recipient,
          recipient.name || "Recipient"
        )
        |> assign(:intro_onboard_active, false)
        |> assign(:intro_onboard_paused, true)

      {:error, _reason} ->
        requested = socket.assigns[:insta_tip_requested_amount] || amount
        offer = Wallets.tip_offer(user.me_file, requested)

        socket
        |> assign(:show_insta_tip_modal, true)
        |> assign(:insta_tip_requested_amount, offer.requested)
        |> assign(:insta_tip_amount, offer.allowed)
        |> assign(:current_balance, offer.wallet)
        |> assign(:insta_tip_notice, insta_tip_offer_notice(offer))
    end
  end

  defp do_handle_event("cancel_insta_tip", _params, socket) do
    socket
    |> assign(:show_insta_tip_modal, false)
    |> assign(:insta_tip_amount, nil)
    |> assign(:insta_tip_requested_amount, nil)
    |> assign(:insta_tip_notice, nil)
  end

  defp do_handle_event("close-insta-tip-modal", _params, socket) do
    socket
    |> assign(:show_insta_tip_modal, false)
    |> assign(:insta_tip_amount, nil)
    |> assign(:insta_tip_requested_amount, nil)
    |> assign(:insta_tip_notice, nil)
  end

  defp do_handle_event("close-insta-tip-thanks-modal", _params, socket) do
    socket
    |> assign(:show_insta_tip_thanks_modal, false)
    |> assign(:insta_tip_thanks_amount, nil)
    |> assign(:insta_tip_thanks_recipient, nil)
  end

  defp insta_tip_offer_notice(%{allowed: allowed}) do
    if Decimal.compare(allowed, Decimal.new("0")) != :gt do
      "Nothing from attention sales is available to tip right now. Open available ads, then come back to this amount."
    end
  end

  defp essentials_open?(socket) do
    case socket.assigns[:current_scope] do
      %{user: %{me_file: %{id: id}}} when is_integer(id) ->
        not Qlarius.Qai.Onboarding.essentials_progress(id).complete?

      _ ->
        false
    end
  rescue
    _ -> false
  end

  defp recipient_id(socket) do
    case socket.assigns[:recipient] do
      %{id: id} -> id
      _ -> nil
    end
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp parse_id(_), do: nil

  defp request_offers_refresh(socket) do
    if socket.assigns[:current_scope] do
      send(self(), :refresh_offers)
    end

    socket
  end

  @doc """
  Starts the offer query without opening the drawer.

  The embed widget calls this once its socket connects, so the first open is
  a class change instead of a database round trip.
  """
  def preload_drawer_offers(socket) do
    maybe_start_offers_load(socket)
  end

  defp ensure_sponster_drawer_open(socket) do
    socket =
      case socket.assigns[:recipient] do
        %{id: id} when is_integer(id) ->
          assign(socket, :surface_resume, Qlarius.Accounts.SurfaceDraft.encode(:drawer, id))

        _ ->
          socket
      end

    me_file =
      socket.assigns.current_scope && socket.assigns.current_scope.user &&
        socket.assigns.current_scope.user.me_file

    socket
    |> ensure_offers_loading()
    |> assign(:show_sponster_drawer, true)
    |> assign(:intro_onboard_paused, true)
    |> assign(:show_split_reminder, false)
    |> then(fn s ->
      if !s.assigns[:tip_only?] && me_file && MeFile.should_show_split_reminder?(me_file) do
        Process.send_after(self(), :show_split_reminder, 1500)
        s
      else
        s
      end
    end)
    |> maybe_schedule_disclaimer_dock_peek()
  end

  # Disclaimer peek fires on every page (Tiqit + Qlink) when the ad drawer opens.
  defp maybe_schedule_disclaimer_dock_peek(socket) do
    schedule_sponster_disclaimer_dock_peek(socket)
  end

  defp bump_sponster_disclaimer_dock_gen(socket) do
    assign(
      socket,
      :sponster_disclaimer_dock_gen,
      (socket.assigns[:sponster_disclaimer_dock_gen] || 0) + 1
    )
  end

  defp schedule_sponster_disclaimer_dock_peek(socket) do
    if authed?(socket.assigns[:current_scope]) do
      gen = (socket.assigns[:sponster_disclaimer_dock_gen] || 0) + 1

      peek_show_ms = @sponster_drawer_slide_ms + @sponster_disclaimer_peek_pause_after_drawer_ms

      peek_hide_ms =
        peek_show_ms + @disclaimer_dock_expand_ms + @disclaimer_dock_hold_visible_ms

      Process.send_after(self(), {:sponster_disclaimer_dock_show, gen}, peek_show_ms)
      Process.send_after(self(), {:sponster_disclaimer_dock_hide, gen}, peek_hide_ms)

      socket
      |> assign(:sponster_disclaimer_dock_gen, gen)
      |> assign(:sponster_disclaimer_dock_visible, false)
    else
      socket
    end
  end

  # Open the drawer without waiting on the query. A fetch already in flight
  # keeps the spinner up; a finished fetch just reveals the list.
  defp ensure_offers_loading(socket) do
    cond do
      socket.assigns[:offers_loaded?] -> assign(socket, :loading_offers, false)
      is_nil(drawer_me_file_id(socket)) -> assign(socket, :loading_offers, false)
      true -> maybe_start_offers_load(socket)
    end
  end

  defp maybe_start_offers_load(socket) do
    cond do
      socket.assigns[:offers_loaded?] ->
        socket

      socket.assigns[:offers_load_ref] ->
        assign(socket, :loading_offers, true)

      true ->
        case drawer_me_file_id(socket) do
          nil ->
            assign(socket, :loading_offers, false)

          me_file_id ->
            token = System.unique_integer([:positive])
            parent = self()

            spawn(fn ->
              allow_repo_sandbox(parent)

              result =
                try do
                  {:ok, build_offer_payload(me_file_id)}
                rescue
                  exception -> {:error, Exception.message(exception)}
                end

              send(parent, {:drawer_offers_loaded, token, result})
            end)

            socket
            |> assign(:offers_load_ref, token)
            |> assign(:loading_offers, true)
        end
    end
  end

  defp allow_repo_sandbox(parent) do
    repo = Qlarius.Repo

    if repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox do
      Ecto.Adapters.SQL.Sandbox.allow(repo, parent, self())
    end
  end

  defp drawer_me_file_id(socket) do
    case socket.assigns[:current_scope] do
      %{user: %{me_file: %{id: id}}} when is_integer(id) -> id
      _ -> nil
    end
  end

  defp load_offers(socket, opts) do
    case drawer_me_file_id(socket) do
      nil ->
        socket
        |> assign(:loading_offers, false)
        |> assign(:offers_loaded?, true)

      me_file_id ->
        apply_offer_payload(socket, build_offer_payload(me_file_id), opts)
    end
  end

  defp build_offer_payload(me_file_id) do
    active_offers = Offers.list_current_three_tap_offers(me_file_id)
    video_offers = Offers.list_current_video_offers(me_file_id)

    video_offers_with_rate =
      Enum.map(video_offers, fn offer ->
        duration = offer.media_run.media_piece.duration || 1
        rate = Decimal.div(offer.offer_amt || Decimal.new("0"), Decimal.new(duration))
        {offer, rate}
      end)
      |> Enum.sort_by(fn {_offer, rate} -> Decimal.to_float(rate) end, :desc)

    {show_tabs, default_selected_ad_type} =
      QlariusWeb.Components.AdsComponents.determine_ad_type_display(
        length(active_offers),
        length(video_offers_with_rate)
      )

    %{
      active_offers: active_offers,
      video_offers: video_offers_with_rate,
      show_tabs: show_tabs,
      default_selected: default_selected_ad_type
    }
  end

  defp apply_offer_payload(socket, payload, opts) do
    selected_ad_type =
      if Keyword.get(opts, :preserve_selected_ad_type, false) do
        preserve_selected_ad_type(
          socket.assigns[:selected_ad_type],
          length(payload.active_offers),
          length(payload.video_offers),
          payload.default_selected
        )
      else
        payload.default_selected
      end

    socket
    |> assign(:active_offers, payload.active_offers)
    |> assign(:video_offers, payload.video_offers)
    |> assign(:show_ad_type_tabs, payload.show_tabs)
    |> assign(:selected_ad_type, selected_ad_type)
    |> assign(:loading_offers, false)
    |> assign(:offers_loaded?, true)
    |> assign(:offers_load_ref, nil)
    |> restore_saved_action()
  end

  defp preserve_selected_ad_type("three_tap", three_tap_count, _video_count, _default)
       when three_tap_count > 0,
       do: "three_tap"

  defp preserve_selected_ad_type("video", _three_tap_count, video_count, _default)
       when video_count > 0,
       do: "video"

  defp preserve_selected_ad_type(_current, _three_tap_count, _video_count, default), do: default

  defp get_current_balance(socket) do
    case socket.assigns[:current_scope] do
      nil -> Decimal.new("0")
      scope -> Wallets.get_user_current_balance(scope.user)
    end
  end

  defp open_auth_sheet(socket, brand) do
    # Already connected — never stack a Connect sheet over an authed wallet.
    if authed?(socket.assigns[:current_scope]) do
      socket
      |> assign(:show_auth_sheet, false)
      |> assign(:show_connect_modal, false)
    else
      socket
      |> assign(:show_auth_sheet, true)
      |> assign(:show_connect_modal, false)
      |> assign(
        :auth_sheet_connect_brand,
        normalize_auth_sheet_connect_brand(brand)
      )
    end
  end

  defp normalize_auth_sheet_connect_brand(nil), do: :qadabra

  defp normalize_auth_sheet_connect_brand(b) when b in [:qadabra, :sponster, :tiqit],
    do: b

  defp normalize_auth_sheet_connect_brand(b) when is_binary(b) do
    case String.downcase(String.trim(b)) do
      "sponster" -> :sponster
      "tiqit" -> :tiqit
      "qadabra" -> :qadabra
      _ -> :qadabra
    end
  end

  defp normalize_auth_sheet_connect_brand(_), do: :qadabra
end
