defmodule QlariusWeb.ConnectLive do
  @moduledoc """
  First-party Connect page: thin shell around `AuthSheet` so public
  sign-in and sign-up share one mobile-number flow (known phone →
  connect; new phone → short registration).

  Query params:

    * `return_to` — local path honored by `redirect_if_user_is_authenticated`
    * `popup=1` — after AuthSheet finalize, navigate to `/auth/popup_done`
    * `ref` / `invite` — silent referral context for new accounts
  """
  use QlariusWeb, :live_view

  alias Qlarius.Accounts.SignupIntent
  alias Qlarius.Onboarding.ContentWelcome
  alias Qlarius.Referrals.Context, as: ReferralContext

  on_mount {QlariusWeb.DetectMobile, :detect_mobile}
  on_mount {QlariusWeb.Live.Helpers.TagSensitivity, :request_metadata}

  def mount(params, session, socket) do
    return_to = ContentWelcome.content_return_path(nil, Map.get(params, "return_to"))
    origin_url = ContentWelcome.sanitize_origin_url(Map.get(params, "origin_url"))
    popup? = Map.get(params, "popup") in ["1", "true"]

    referral_context =
      ReferralContext.from_url(Map.get(params, "ref") || Map.get(params, "invite")) ||
        ReferralContext.from_url(Map.get(session, "referral_code")) ||
        ReferralContext.none()

    stored_intent =
      session
      |> Map.get(SignupIntent.session_key())
      |> SignupIntent.from_session()

    signup_intent =
      SignupIntent.fill_return_to(
        stored_intent,
        session["user_return_to"] || session[:user_return_to]
      )

    intro_context = infer_intro_context(return_to, origin_url, popup?, signup_intent)

    socket =
      socket
      |> assign(:page_title, "Connect")
      |> assign(:return_to, return_to)
      |> assign(:content_origin_url, origin_url)
      |> assign(:popup?, popup?)
      |> assign(:intro_context, intro_context)
      |> assign(:show_auth_sheet, true)
      |> assign(:auth_referral_context, referral_context)
      |> assign(:signup_intent, signup_intent)

    if stored_intent || SignupIntent.task?(signup_intent) || is_binary(signup_intent["brand"]) do
      Qlarius.Accounts.SignupEvents.record(:auth_started, %{
        attempt_id: signup_intent["id"],
        surface: "on_connect_page",
        brand: signup_intent["brand"],
        action_class: SignupIntent.action_class(signup_intent),
        sign_in: "code",
        rollout: Qlarius.Accounts.SignupRollout.group(signup_intent["id"]),
        outcome: "started"
      })
    end

    {:ok, socket}
  end

  def handle_event("close_auth_sheet", _params, socket) do
    if socket.assigns.popup? do
      {:noreply, push_event(socket, "qadabra:close-popup", %{})}
    else
      socket = push_clear_intent(socket)
      target = socket.assigns.return_to || ~p"/"
      {:noreply, push_navigate(socket, to: target)}
    end
  end

  def handle_event("referral_code_from_storage", %{"code" => code}, socket) do
    if is_nil(socket.assigns.auth_referral_context) do
      {:noreply, assign(socket, :auth_referral_context, ReferralContext.from_url(code))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("referral_code_from_storage", _params, socket), do: {:noreply, socket}

  defp push_clear_intent(socket) do
    case socket.assigns.signup_intent do
      %{"id" => id} when is_binary(id) ->
        push_event(socket, "qadabra:clear-signup-intent", %{id: id})

      _ ->
        socket
    end
  end

  defp infer_intro_context(return_to, origin_url, popup?, signup_intent) do
    brand = is_map(signup_intent) && Map.get(signup_intent, "brand")

    cond do
      (is_binary(return_to) and String.starts_with?(return_to, "/@")) or brand == "qlink" ->
        :qlink

      popup? or is_binary(origin_url) or
          (is_binary(return_to) and String.starts_with?(return_to, "/tiqit/")) ->
        :publisher

      true ->
        :direct
    end
  end

  def render(assigns) do
    ~H"""
    <div id="connect-page" phx-hook="ConnectPage" class="min-h-screen flex flex-col bg-base-200/40">
      <div id="connect-referral-loader" phx-hook="RegistrationReferralCode" class="hidden" />
      <div class="flex-shrink-0 py-8 md:py-12 flex justify-center">
        <img
          src="/images/qadabra_full_gray_opt.svg"
          alt="Qadabra"
          class="h-12 md:h-16 w-auto"
        />
      </div>

      <.live_component
        module={QlariusWeb.Components.AuthSheet}
        id="connect-auth-sheet"
        show={@show_auth_sheet}
        surface={:on_connect_page}
        intro_context={@intro_context}
        referral_context={@auth_referral_context}
        signup_intent={@signup_intent}
        content_return_to={@return_to}
        content_origin_url={@content_origin_url}
        client_ip={assigns[:user_ip] || "0.0.0.0"}
        user_agent={@user_agent}
        connect_brand={:qadabra}
        popup={@popup?}
        on_cancel={JS.push("close_auth_sheet")}
      />
    </div>
    """
  end
end
