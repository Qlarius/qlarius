defmodule QlariusWeb.Components.AuthSheet do
  @moduledoc """
  Public-auth LiveComponent. Handles both **sign-in** (B2) and
  **sign-up** (B3) for anonymous visitors on a Qlink/qadabra-family
  surface, completing authentication *in place* (no page navigation)
  via the `FinalizeToken` exchange + `AuthFinalize` JS hook.

  ## State machine

      :phone            # mobile number entry
        ↓ send_code (may Twilio-gate unknown phones before SMS when filter on)
        ├─ fails gate ─── :carrier_rejected (optional durable block replay)
        └─ passes ───── :code
      :code             # OTP entry (also branch back on finalize error)
        ↓ verify_code (→ carrier validation unless pre-checked at send_code)
        ↓
        ┌─── known phone ─────── :finalizing ─── (socket reconnect) → done
        └─── unknown phone ──── :signup_intro → :alias → :data → :confirm → :creating
                                                                            ↓
                                                                    :finalizing → done

  An `:iframe_hint`-driven interstitial (`render_state/1` `in_iframe:
  true`) short-circuits the whole flow and directs visitors to open
  Qadabra in a new tab, since cross-origin cookie constraints make
  in-place auth unreliable there.

  See `docs/qlink_auth_refactor_plan.md` §5.1, §5.2, §5.9.

  ## Parent-facing API

      <.live_component
        module={QlariusWeb.Components.AuthSheet}
        id="auth-sheet"
        show={@show_auth_sheet}
        surface={:on_qlink_page}
        referral_context={@referral_context}
        resume={"tip:\#{@jar_id}"}
        on_cancel={JS.push("close_auth_sheet")}
        iframe_hint={false}
      />

  The parent toggles `show` to open/close the sheet. When the user
  completes auth the browser socket reconnects and the re-mounted parent
  LV will re-render with `@current_scope.user` populated — at which point
  it should set `show={false}` (or simply stop rendering the component
  entirely) so the sheet disappears.

  ## Required assigns

    * `:id` — DOM id, used as `phx-hook` attachment point
    * `:show` — boolean; parent decides when to open

  ## Optional assigns

    * `:surface` — atom tag for telemetry (e.g. `:on_qlink_page`)
    * `:referral_context` — `%Qlarius.Referrals.Context{}` or `nil`;
      applied as the `referral_code` when a new user is created in the
      sign-up branch
    * `:resume` — opaque resume intent string (e.g. `"tip:42"`), stashed
      in session on finalize for the post-reconnect handler
    * `:iframe_hint` — server-side best-guess of iframe context; the JS
      hook corrects this on first mount
    * `:on_cancel` — `Phoenix.LiveView.JS` command forwarded on close
    * `:client_ip` — best-effort client IP string (from the parent LV's
      `GetUserIP` on_mount hook); used as the per-IP bucket key for
      `send_code` rate limiting. Defaults to `"0.0.0.0"` when the
      parent can't resolve an IP, in which case the per-IP gate is
      skipped (see `Qlarius.Auth.RateLimit`).
    * `:connect_brand` — `:qadabra` | `:sponster` | `:tiqit`; selects the
      header logo on the `:phone` and `:code` steps only (defaults to
      `:qadabra`). Does not change the sign-up intro pane.
    * `:popup` — when true, `AuthFinalize` navigates to `/auth/popup_done`
      after a successful session finalize (Connect popup from iframes).
  """

  use QlariusWeb, :live_component

  alias Phoenix.LiveView.JS
  alias Qlarius.Accounts
  alias Qlarius.Accounts.AliasGenerator
  alias Qlarius.Accounts.SignupIntent
  alias Qlarius.Accounts.DevProxySignup
  alias Qlarius.Auth, as: AuthCtx
  alias Qlarius.Auth.AuditLog
  alias Qlarius.Auth.PhoneCarrierRejection
  alias Qlarius.Auth.PhoneCarrierRejections
  alias Qlarius.Auth.RateLimit
  alias Qlarius.Onboarding.ContentWelcome
  alias Qlarius.Onboarding.SetupInvite
  alias Qlarius.Referrals.Context, as: ReferralContext
  alias Qlarius.Services.Twilio
  alias Qlarius.YouData.Traits
  alias QlariusWeb.Auth.FinalizeToken
  alias QlariusWeb.Components.AuthSteps
  alias QlariusWeb.Live.Helpers.ZipCodeLookup

  # Time to keep the overlay mounted after the parent sets `show: false`,
  # so backdrop + panel exit animations can finish before unmounting.
  @auth_sheet_exit_ms 360
  @dev_routes? Application.compile_env(:qlarius, :dev_routes, false)

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:state, :phone)
     |> assign(:mobile_number, "")
     |> assign(:mobile_number_error, nil)
     |> assign(:verification_code, "")
     |> assign(:verification_code_error, nil)
     |> assign(:finalize_error, nil)
     |> assign(:signup_error, nil)
     # Counts successful sends; keys the Resend button so its countdown restarts.
     |> assign(:code_sends, 0)
     |> assign(:in_iframe, false)
     |> assign(:signup_initialized, false)
     |> assign(:true_user_id, nil)
     |> assign(:age_tag_timezone, nil)
     |> assign(:carrier_info, nil)
     |> assign(:pending_carrier_info, nil)
     |> assign(:carrier_rejection_message, nil)
     |> assign(:modal_overlay_visible, false)
     |> assign(:modal_exiting, false)
     |> assign(:exit_timer_ref, nil)
     |> assign(:popup, false)
     |> assign(:created_user_alias, nil)
     |> assign(:created_me_file_id, nil)
     |> assign(:welcome_show_qai_card, false)
     |> assign(:welcome_snapshot, nil)
     |> assign(:welcome_ads_loading?, false)
     |> assign(:welcome_return_to, nil)
     |> assign(:welcome_destination, :none)
     |> assign(:welcome_handoff_blocked, false)
     |> assign(:welcome_handoff_fallback_url, nil)
     |> assign(:content_return_to, nil)
     |> assign(:content_origin_url, nil)
     |> assign(:essentials_survey_id, nil)
     |> assign(:signup_intent, nil)
     |> assign(:dev_content_welcome_fixture?, false)}
  end

  @impl true
  def update(%{refresh_welcome_snapshot: true} = assigns, socket) do
    settle? = Map.get(assigns, :settle_welcome_ads_loading) == true

    socket =
      socket
      |> assign(:id, Map.get(assigns, :id, socket.assigns[:id]))
      |> refresh_welcome_snapshot(settle?)

    {:ok, socket}
  end

  def update(assigns, socket) do
    exit_done? = Map.get(assigns, :__auth_sheet_exit_done__) == true

    parent_show =
      case Map.fetch(assigns, :show) do
        {:ok, v} -> !!v
        :error -> if exit_done?, do: !!socket.assigns[:show], else: false
      end

    was_overlay_visible = socket.assigns[:modal_overlay_visible] == true
    was_exiting = socket.assigns[:modal_exiting] == true

    # Parent often resets `connect_brand` to :qadabra in the same patch as
    # `show: false` while we keep the overlay mounted for the exit animation.
    # Ignore that reset until the overlay is fully dismissed so the header
    # logo does not flash back to Qadabra mid-close.
    #
    # Note: LiveView still re-renders this component on every patch; stable
    # `connect_brand` only keeps assigns consistent. A separate visual "pop"
    # came from swapping panel enter/exit keyframes that used `scale()` —
    # see `app.css` (translateY + opacity only).
    preserve_connect_brand? =
      not parent_show && (was_overlay_visible || was_exiting)

    connect_brand =
      if preserve_connect_brand? do
        socket.assigns[:connect_brand] || :qadabra
      else
        normalize_connect_brand(Map.get(assigns, :connect_brand, socket.assigns[:connect_brand]))
      end

    socket =
      socket
      |> assign(:id, assigns.id)
      |> assign(:show, parent_show)
      |> assign(:surface, Map.get(assigns, :surface, socket.assigns[:surface]))
      |> assign(
        :intro_context,
        resolve_intro_context(
          Map.get(assigns, :intro_context, socket.assigns[:intro_context]),
          Map.get(assigns, :surface, socket.assigns[:surface])
        )
      )
      |> assign(
        :referral_context,
        Map.get(assigns, :referral_context, socket.assigns[:referral_context])
      )
      |> assign(:resume, Map.get(assigns, :resume, socket.assigns[:resume]))
      |> assign(:on_cancel, Map.get(assigns, :on_cancel, socket.assigns[:on_cancel]) || %JS{})
      |> assign(:client_ip, Map.get(assigns, :client_ip, socket.assigns[:client_ip]) || "0.0.0.0")
      |> assign(:user_agent, Map.get(assigns, :user_agent, socket.assigns[:user_agent]))
      |> assign(:connect_brand, connect_brand)
      |> assign(:popup, Map.get(assigns, :popup, socket.assigns[:popup]) == true)
      |> assign(
        :signup_intent,
        Map.get(assigns, :signup_intent, socket.assigns[:signup_intent])
      )
      |> assign(
        :content_return_to,
        Map.get(assigns, :content_return_to, socket.assigns[:content_return_to])
      )
      |> assign(
        :content_origin_url,
        Map.get(assigns, :content_origin_url, socket.assigns[:content_origin_url])
      )
      |> assign(
        :backdrop_class,
        Map.get(assigns, :backdrop_class, socket.assigns[:backdrop_class]) ||
          "bg-black/60 backdrop-blur-sm"
      )
      |> assign(
        :panel_border_class,
        Map.get(assigns, :panel_border_class, socket.assigns[:panel_border_class]) ||
          "border border-widget-300"
      )
      |> assign(
        :panel_radius_class,
        Map.get(assigns, :panel_radius_class, socket.assigns[:panel_radius_class]) ||
          QlariusWeb.Components.GiftModalComponents.modal_sheet_panel_radius_class()
      )
      |> assign(
        :overlay_z_class,
        Map.get(assigns, :overlay_z_class, socket.assigns[:overlay_z_class]) || "z-[70]"
      )
      |> maybe_apply_iframe_hint(Map.get(assigns, :iframe_hint, :not_provided))
      |> maybe_apply_dev_content_welcome_fixture(assigns)

    socket =
      cond do
        exit_done? && parent_show ->
          socket
          |> cancel_auth_sheet_exit_timer()
          |> assign(:modal_exiting, false)
          |> assign(:modal_overlay_visible, true)

        exit_done? ->
          socket
          |> cancel_auth_sheet_exit_timer()
          |> assign(:modal_overlay_visible, false)
          |> assign(:modal_exiting, false)

        parent_show ->
          socket
          |> cancel_auth_sheet_exit_timer()
          |> assign(:modal_overlay_visible, true)
          |> assign(:modal_exiting, false)

        was_overlay_visible && not parent_show && socket.assigns[:modal_exiting] != true ->
          ref =
            Phoenix.LiveView.send_update_after(
              self(),
              __MODULE__,
              [
                id: socket.assigns.id,
                __auth_sheet_exit_done__: true,
                connect_brand: socket.assigns[:connect_brand] || :qadabra
              ],
              @auth_sheet_exit_ms
            )

          socket
          |> cancel_auth_sheet_exit_timer()
          |> assign(:exit_timer_ref, ref)
          |> assign(:modal_exiting, true)

        was_overlay_visible && not parent_show ->
          socket

        true ->
          socket
          |> cancel_auth_sheet_exit_timer()
          |> assign(:modal_overlay_visible, false)
          |> assign(:modal_exiting, false)
      end

    {:ok, socket}
  end

  defp cancel_auth_sheet_exit_timer(socket) do
    case socket.assigns[:exit_timer_ref] do
      ref when is_reference(ref) ->
        Process.cancel_timer(ref)
        assign(socket, :exit_timer_ref, nil)

      _ ->
        assign(socket, :exit_timer_ref, nil)
    end
  end

  defp normalize_connect_brand(nil), do: :qadabra

  defp normalize_connect_brand(b) when b in [:qadabra, :sponster, :tiqit], do: b

  defp normalize_connect_brand(b) when is_binary(b) do
    case String.downcase(String.trim(b)) do
      "sponster" -> :sponster
      "tiqit" -> :tiqit
      "qadabra" -> :qadabra
      _ -> :qadabra
    end
  end

  defp normalize_connect_brand(_), do: :qadabra

  defp resolve_intro_context(context, _surface) when context in [:direct, :publisher, :qlink],
    do: context

  defp resolve_intro_context(_context, :on_widget_standalone), do: :publisher

  defp resolve_intro_context(_context, surface) when surface in [:on_qlink_page, :on_qlinkin_bio],
    do: :qlink

  defp resolve_intro_context(_context, _surface), do: :direct

  # Dev-routes-only: jump straight to the embedded content welcome so local
  # browsers can exercise AuthFinalize window.open without signup/OTP.
  defp maybe_apply_dev_content_welcome_fixture(socket, assigns) do
    enabled? = @dev_routes? and Map.get(assigns, :fixture_content_welcome) == true

    if enabled? and socket.assigns[:state] != :signup_welcome do
      destination =
        ContentWelcome.resolve_destination(
          intent: Map.get(assigns, :signup_intent, socket.assigns[:signup_intent]),
          path: Map.get(assigns, :content_return_to, socket.assigns[:content_return_to]),
          origin_url: Map.get(assigns, :content_origin_url, socket.assigns[:content_origin_url])
        )

      snapshot =
        Map.get(assigns, :fixture_welcome_snapshot) ||
          %{
            funds: Decimal.new("3.00"),
            funds_positive?: true,
            ads_amount: Decimal.new("1.25"),
            ads_count: 2,
            ads_positive?: true,
            ads_pending?: false
          }

      socket
      |> assign(:state, :signup_welcome)
      |> assign(:created_user_alias, Map.get(assigns, :fixture_alias) || "FixtureUser")
      |> assign(:created_me_file_id, nil)
      |> assign(:welcome_show_qai_card, false)
      |> assign(:welcome_snapshot, snapshot)
      |> assign(:welcome_ads_loading?, not snapshot.ads_positive?)
      |> assign(:welcome_destination, destination)
      |> assign(:welcome_return_to, ContentWelcome.destination_href(destination))
      |> assign(:welcome_handoff_blocked, false)
      |> assign(:welcome_handoff_fallback_url, nil)
      |> assign(:dev_content_welcome_fixture?, true)
    else
      socket
    end
  end

  defp connect_brand_header_logo(:sponster) do
    %{
      src: "/images/Sponster_logo_color_horiz.svg",
      alt: "Sponster",
      class: "h-9 w-auto max-w-[min(18rem,88vw)] object-contain md:h-11"
    }
  end

  defp connect_brand_header_logo(:tiqit) do
    %{
      src: "/images/Tiqit_logo_color_horiz.svg",
      alt: "Tiqit",
      class: "h-9 w-auto max-w-[min(18rem,88vw)] object-contain md:h-11"
    }
  end

  defp connect_brand_header_logo(_) do
    %{
      src: "/images/qadabra_full_gray_opt.svg",
      alt: "Qadabra",
      class: "h-10 w-auto max-w-[min(20rem,88vw)] object-contain md:h-11"
    }
  end

  # Apply the server-side iframe heuristic once, before the JS hook has
  # had a chance to confirm. We don't want to overwrite a later JS
  # confirmation, so only apply on the very first `update/2`.
  defp maybe_apply_iframe_hint(%{assigns: %{iframe_hint_applied: true}} = socket, _hint),
    do: socket

  defp maybe_apply_iframe_hint(socket, :not_provided), do: socket

  defp maybe_apply_iframe_hint(socket, hint) when is_boolean(hint) do
    socket
    |> assign(:in_iframe, hint)
    |> assign(:iframe_hint_applied, true)
  end

  defp maybe_apply_iframe_hint(socket, _hint),
    do: assign(socket, :iframe_hint_applied, true)

  # --------------------------------------------------------------------
  # Phone / OTP events (sign-in and sign-up share these)
  # --------------------------------------------------------------------

  @impl true
  def handle_event("iframe-status", %{"in_iframe" => in_iframe}, socket) do
    {:noreply, assign(socket, :in_iframe, !!in_iframe)}
  end

  def handle_event("update_mobile", params, socket) do
    raw = Map.get(params, "value", "") || ""

    {:noreply,
     socket
     |> assign(:mobile_number, AuthSteps.format_phone_number(to_string(raw)))
     |> assign(:mobile_number_error, nil)
     |> assign(:true_user_id, nil)
     |> assign(:age_tag_timezone, nil)}
  end

  def handle_event("send_code", _params, socket) do
    phone = socket.assigns.mobile_number
    formatted = format_phone(phone)
    ip = socket.assigns.client_ip
    surface = socket.assigns.surface

    cond do
      not valid_phone_shape?(phone) ->
        AuditLog.log(:"send_code.denied", %{
          phone: formatted,
          ip: ip,
          surface: surface,
          reason: :invalid_phone
        })

        {:noreply, assign(socket, :mobile_number_error, "Enter a valid 10-digit number.")}

      DevProxySignup.otp_destination(formatted) == :invalid ->
        AuditLog.log(:"send_code.denied", %{
          phone: formatted,
          ip: ip,
          surface: surface,
          reason: :invalid_number
        })

        {:noreply,
         socket
         |> assign(:state, :carrier_rejected)
         |> assign(:carrier_rejection_message, Twilio.invalid_number_message())}

      true ->
        # Order matters: check per-phone first so we don't leak IP-bucket
        # state to users who can't even pass the phone gate, and so a
        # single abusive IP burning through the IP bucket still trips
        # the per-phone limit for attempted victims.
        case rate_check_send_code(formatted, ip) do
          :ok ->
            case DevProxySignup.otp_destination(formatted) do
              {:ok, destination} -> dispatch_send_code(socket, formatted, destination)
              _ -> maybe_gate_send_code(socket, formatted)
            end

          {:denied, reason, retry_after_s} ->
            AuditLog.log(:"send_code.denied", %{
              phone: formatted,
              ip: ip,
              surface: surface,
              reason: reason,
              retry_after_s: retry_after_s
            })

            {:noreply,
             assign(
               socket,
               :mobile_number_error,
               "Too many attempts. Try again in about #{humanize_retry_after(retry_after_s)}."
             )}
        end
    end
  end

  def handle_event("update_verification_code", %{"verification_code" => code}, socket) do
    {:noreply,
     socket
     |> assign(:verification_code, code)
     |> assign(:verification_code_error, nil)}
  end

  def handle_event("verify_code", %{"code" => code}, socket) do
    verify(assign(socket, :verification_code, code))
  end

  def handle_event("verify_code", _params, socket), do: verify(socket)

  def handle_event("back_to_phone", _params, socket) do
    digits =
      (socket.assigns.mobile_number || "")
      |> String.replace(~r/\D/, "")
      |> String.slice(0, 10)

    {:noreply,
     socket
     |> assign(:state, :phone)
     |> assign(:mobile_number, AuthSteps.format_phone_number(digits))
     |> assign(:verification_code, "")
     |> assign(:verification_code_error, nil)
     |> assign(:finalize_error, nil)
     |> assign(:pending_carrier_info, nil)
     |> assign(:carrier_rejection_message, nil)}
  end

  def handle_event("retry_finalize", _params, socket) do
    verify(socket)
  end

  def handle_event("auth:finalize_failed", %{"reason" => reason}, socket) do
    # Client-reported failure. The controller already logged the
    # server-side decision; this line captures how the hook
    # classified it (useful for correlating, e.g., "rate_limited"
    # reported here vs. 429 responses in the controller log).
    AuditLog.log(:"finalize_session.denied", %{
      ip: socket.assigns.client_ip,
      surface: socket.assigns.surface,
      reason: classify_finalize_reason(reason),
      source: :client_hook
    })

    Qlarius.Accounts.SignupEvents.record(:restore_failed, %{
      attempt_id: socket.assigns[:signup_intent] && socket.assigns.signup_intent["id"],
      surface: surface_to_string(socket.assigns.surface),
      outcome: classify_finalize_reason(reason) |> Atom.to_string(),
      rollout:
        Qlarius.Accounts.SignupRollout.group(
          socket.assigns[:signup_intent] && socket.assigns.signup_intent["id"]
        )
    })

    message =
      case reason do
        "rate_limited" ->
          "Too many sign-in attempts from this device. Try again in about an hour."

        _ ->
          "Something went wrong finishing sign-in. Try again."
      end

    {:noreply,
     socket
     |> assign(:state, :code)
     |> assign(:finalize_error, message)}
  end

  def handle_event("auth:finalize_failed", _params, socket) do
    handle_event("auth:finalize_failed", %{"reason" => "unknown"}, socket)
  end

  # --------------------------------------------------------------------
  # Sign-up events (B3). These are only reachable after `verify_code/1`
  # promotes an unknown-phone visitor into `:signup_intro` then `:alias`, so the heavy sign-up
  # assigns (trait lookups, alias generator output) are guaranteed to be
  # present via `init_signup_assigns/1`.
  # --------------------------------------------------------------------

  def handle_event("select_base_name", %{"base_name" => base_name}, socket) do
    available_numbers = AliasGenerator.generate_available_numbers(base_name, 5)

    {:noreply,
     socket
     |> assign(:selected_base, base_name)
     |> assign(:available_numbers, available_numbers)
     |> assign(:selected_number, nil)
     |> assign(:alias, "")
     |> assign(:alias_error, nil)}
  end

  def handle_event("select_number", %{"number" => number}, socket) do
    base_name = socket.assigns.selected_base
    full_alias = "#{base_name}-#{number}"

    {:noreply,
     socket
     |> assign(:selected_number, number)
     |> assign(:alias, full_alias)
     |> assign(:alias_error, nil)}
  end

  def handle_event("regenerate_base_names", _params, socket) do
    case Hammer.check_rate(regenerate_key("base", socket), 60_000, 10) do
      {:allow, _count} ->
        {:noreply,
         socket
         |> assign(:base_names, AliasGenerator.generate_base_names(5))
         |> assign(:selected_base, nil)
         |> assign(:available_numbers, [])
         |> assign(:selected_number, nil)
         |> assign(:alias, "")
         |> assign(:alias_error, nil)}

      {:deny, _limit} ->
        {:noreply, assign(socket, :alias_error, "Please wait before regenerating again.")}
    end
  end

  def handle_event("regenerate_numbers", _params, socket) do
    case socket.assigns.selected_base do
      nil ->
        {:noreply, socket}

      base_name ->
        case Hammer.check_rate(regenerate_key("numbers", socket), 60_000, 10) do
          {:allow, _count} ->
            {:noreply,
             socket
             |> assign(
               :available_numbers,
               AliasGenerator.generate_available_numbers(base_name, 5)
             )
             |> assign(:selected_number, nil)
             |> assign(:alias, "")
             |> assign(:alias_error, nil)}

          {:deny, _limit} ->
            {:noreply, assign(socket, :alias_error, "Please wait before regenerating again.")}
        end
    end
  end

  def handle_event("select_sex", %{"sex_id" => sex_id}, socket) do
    parsed =
      case sex_id do
        "" -> nil
        id when is_binary(id) -> String.to_integer(id)
        id when is_integer(id) -> id
      end

    {:noreply, assign(socket, :sex_trait_id, parsed)}
  end

  def handle_event("update_birthdate", params, socket) do
    year = Map.get(params, "year", socket.assigns.birthdate_year)
    month = Map.get(params, "month", socket.assigns.birthdate_month)
    day = Map.get(params, "day", socket.assigns.birthdate_day)

    {:noreply,
     socket
     |> assign(:birthdate_year, year)
     |> assign(:birthdate_month, month)
     |> assign(:birthdate_day, day)
     |> validate_birthdate()}
  end

  def handle_event("lookup_zip_code", %{"zip" => zip_code}, socket) do
    {:noreply, ZipCodeLookup.handle_zip_lookup(socket, zip_code)}
  end

  def handle_event("toggle_confirmation", %{"checked" => checked}, socket) do
    {:noreply, assign(socket, :confirmation_checked, checked == "true")}
  end

  def handle_event("toggle_legal_confirmation", %{"checked" => checked}, socket) do
    {:noreply, assign(socket, :legal_confirmation_checked, checked == "true")}
  end

  def handle_event("start_tagging", _, %{assigns: %{state: :data}} = socket) do
    {:noreply, AuthSteps.start_tagging(socket)}
  end

  def handle_event("start_tagging", _, socket), do: {:noreply, socket}

  # Linear next/back through the sign-up steps. We deliberately keep a
  # flat state machine (no `:current_step` index) — each transition is
  # guarded by `can_advance?/1` so buttons only enable once the current
  # step is complete.
  def handle_event("signup_next", _params, socket) do
    {:noreply, advance_signup(socket)}
  end

  def handle_event("signup_back", _params, socket) do
    {:noreply, retreat_signup(socket)}
  end

  def handle_event("signup_intro_continue", _params, socket) do
    {:noreply, assign(socket, :state, :alias)}
  end

  def handle_event("welcome_show_qai", _params, socket) do
    {:noreply, assign(socket, :welcome_show_qai_card, true)}
  end

  def handle_event("welcome_back_to_choices", _params, socket) do
    {:noreply, assign(socket, :welcome_show_qai_card, false)}
  end

  def handle_event("complete_welcome", params, socket) do
    cond do
      content_welcome?(socket) and Map.has_key?(params, "action") ->
        complete_content_welcome(socket, params["action"])

      true ->
        navigate_to =
          case Map.get(params, "navigate_to") do
            "/" <> _ = path -> path
            _ -> nil
          end

        {:noreply,
         socket
         |> assign(:state, :finalizing)
         |> push_event("qadabra:complete-auth-reconnect", %{navigate_to: navigate_to})}
    end
  end

  def handle_event("welcome_handoff_blocked", %{"action" => action}, socket) do
    action = ContentWelcome.sanitize_action(action)
    url = ContentWelcome.handoff_url(action, socket.assigns[:welcome_destination] || :none)

    {:noreply,
     socket
     |> assign(:welcome_handoff_blocked, true)
     |> assign(:welcome_handoff_fallback_url, url)
     |> assign(:state, :signup_welcome)}
  end

  def handle_event("welcome_handoff_blocked", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("welcome_handoff_done", _params, socket) do
    if socket.assigns[:dev_content_welcome_fixture?] do
      # Keep the welcome sheet mounted so a second action can be clicked.
      {:noreply, assign(socket, :welcome_handoff_blocked, false)}
    else
      {:noreply,
       socket
       |> assign(:state, :finalizing)
       |> push_event("qadabra:complete-auth-reconnect", %{navigate_to: nil})}
    end
  end

  def handle_event("submit_signup", _params, socket) do
    if socket.assigns.state == :confirm and can_complete?(socket.assigns) do
      create_user_and_finalize(socket)
    else
      {:noreply, assign(socket, :signup_error, "Please complete all required fields.")}
    end
  end

  # --------------------------------------------------------------------
  # Sign-in / sign-up decision and post-verify flow
  # --------------------------------------------------------------------

  defp verify(socket) do
    phone = socket.assigns.mobile_number
    code = socket.assigns.verification_code
    formatted = format_phone(phone)
    bypass = Application.get_env(:qlarius, :bypass_phone_verification, false)

    otp_result =
      cond do
        bypass and code == "000000" ->
          {:ok, :verified}

        true ->
          case DevProxySignup.otp_destination(formatted) do
            {:ok, destination} -> Twilio.verify_code(destination, code)
            :invalid -> {:error, :invalid_preview}
            _ -> Twilio.verify_code(formatted, code)
          end
      end

    case otp_result do
      {:ok, :verified} ->
        handle_verified(socket, formatted, bypass)

      {:error, :invalid_preview} ->
        AuditLog.log(:"verify_code.denied", %{
          phone: formatted,
          ip: socket.assigns.client_ip,
          surface: socket.assigns.surface,
          reason: :invalid_number
        })

        {:noreply,
         socket
         |> assign(:state, :carrier_rejected)
         |> assign(:verification_code, "")
         |> assign(:carrier_rejection_message, Twilio.invalid_number_message())}

      {:error, _reason} ->
        AuditLog.log(:"verify_code.denied", %{
          phone: formatted,
          ip: socket.assigns.client_ip,
          surface: socket.assigns.surface,
          reason: :incorrect_code
        })

        {:noreply,
         socket
         |> assign(:verification_code, "")
         |> assign(:verification_code_error, "Invalid code. Try again.")}
    end
  end

  # After OTP success we run carrier validation (same contract as
  # `RegistrationLive`), then branch sign-in vs sign-up on whether the
  # phone is attached to an existing user.
  defp handle_verified(socket, formatted_phone, true = _bypass) do
    # Mirror RegistrationLive's dev-mode fake carrier info so downstream
    # logic (which expects a map) doesn't need a separate branch.
    carrier_info = %{
      type: "mobile",
      valid: true,
      country_code: "US",
      carrier_name: "[DEV MODE]",
      error_code: nil
    }

    branch_on_user(socket, formatted_phone, carrier_info)
  end

  defp handle_verified(socket, formatted_phone, false = _bypass) do
    case DevProxySignup.otp_destination(formatted_phone) do
      {:ok, _destination} ->
        branch_on_user(socket, formatted_phone, %{
          type: "mobile",
          valid: true,
          country_code: "US",
          carrier_name: "mobile",
          error_code: nil
        })

      _ ->
        handle_verified_carrier(socket, formatted_phone)
    end
  end

  defp handle_verified_carrier(socket, formatted_phone) do
    case socket.assigns[:pending_carrier_info] do
      %{} = carrier_info ->
        socket
        |> assign(:pending_carrier_info, nil)
        |> branch_on_user(formatted_phone, carrier_info)

      _ ->
        case Twilio.validate_carrier(formatted_phone) do
          {:ok, carrier_info} ->
            branch_on_user(socket, formatted_phone, carrier_info)

          {:error, reason, message} ->
            AuditLog.log(:"verify_code.denied", %{
              phone: formatted_phone,
              ip: socket.assigns.client_ip,
              surface: socket.assigns.surface,
              reason: reason
            })

            {:noreply,
             socket
             |> assign(:verification_code, "")
             |> assign(:verification_code_error, message)}
        end
    end
  end

  defp branch_on_user(socket, formatted_phone, carrier_info) do
    socket = assign(socket, :carrier_info, carrier_info)
    ip = socket.assigns.client_ip
    surface = socket.assigns.surface

    case DevProxySignup.resolve_true_user(formatted_phone) do
      {:ok, true_user} ->
        require Logger

        Logger.info("🧑‍💼 DEV-PROXY-SIGNUP: attaching new user under account id=#{true_user.id}")

        AuditLog.log(:"verify_code.allowed", %{
          phone: formatted_phone,
          ip: ip,
          surface: surface,
          outcome: :new_user_branch,
          true_user_id: true_user.id
        })

        {:noreply,
         socket
         |> assign(:true_user_id, true_user.id)
         |> assign(:age_tag_timezone, true_user.timezone)
         |> init_signup_assigns()
         |> assign(:state, :signup_intro)
         |> assign(:verification_code_error, nil)
         |> assign(:finalize_error, nil)}

      {:error, :true_user_missing} ->
        AuditLog.log(:"verify_code.denied", %{
          phone: formatted_phone,
          ip: ip,
          surface: surface,
          reason: :dev_proxy_true_user_missing
        })

        {:noreply,
         socket
         |> assign(:true_user_id, nil)
         |> assign(:age_tag_timezone, nil)
         |> assign(:verification_code, "")
         |> assign(:verification_code_error, DevProxySignup.missing_true_user_message())}

      :invalid ->
        AuditLog.log(:"verify_code.denied", %{
          phone: formatted_phone,
          ip: ip,
          surface: surface,
          reason: :invalid_number
        })

        {:noreply,
         socket
         |> assign(:true_user_id, nil)
         |> assign(:age_tag_timezone, nil)
         |> assign(:state, :carrier_rejected)
         |> assign(:verification_code, "")
         |> assign(:carrier_rejection_message, Twilio.invalid_number_message())}

      :ignore ->
        branch_on_existing_or_signup(
          assign(socket, true_user_id: nil, age_tag_timezone: nil),
          formatted_phone
        )
    end
  end

  defp branch_on_existing_or_signup(socket, formatted_phone) do
    ip = socket.assigns.client_ip
    surface = socket.assigns.surface

    case AuthCtx.get_user_by_phone(formatted_phone) do
      nil ->
        AuditLog.log(:"verify_code.allowed", %{
          phone: formatted_phone,
          ip: ip,
          surface: surface,
          outcome: :new_user_branch
        })

        # Unknown phone → sign-up. Lazy-init the heavy assigns now.
        {:noreply,
         socket
         |> init_signup_assigns()
         |> assign(:state, :signup_intro)
         |> assign(:verification_code_error, nil)
         |> assign(:finalize_error, nil)}

      user ->
        AuditLog.log(:"verify_code.allowed", %{
          phone: formatted_phone,
          ip: ip,
          surface: surface,
          outcome: :signed_in,
          user_id: user.id
        })

        finalize_for_user(socket, user)
    end
  end

  defp finalize_for_user(socket, user) do
    token = new_user_finalize_token(socket, user)

    socket =
      socket
      |> assign(:state, :finalizing)
      |> assign(:verification_code_error, nil)
      |> assign(:finalize_error, nil)
      |> assign(:signup_error, nil)

    if task_first_direct?(socket) and SignupIntent.task?(socket.assigns[:signup_intent]) do
      navigate_to = SignupIntent.destination(socket.assigns[:signup_intent], account: :returning)

      {:noreply,
       socket
       |> push_event("qadabra:finalize-auth", %{token: token, defer_reconnect: true})
       |> push_event("qadabra:complete-auth-reconnect", %{navigate_to: navigate_to})
       |> tap(fn _ -> record_destination(socket, :returning) end)}
    else
      {:noreply, push_event(socket, "qadabra:finalize-auth", %{token: token})}
    end
  end

  defp finalize_new_user_with_welcome(socket, user, me_file) do
    essentials_id = Qlarius.System.get_global_variable_int("STRONG_START_SURVEY_ID", nil)

    if task_first_direct?(socket) do
      finalize_new_user_to_destination(socket, user, me_file, essentials_id)
    else
      show_signup_welcome(socket, user, essentials_id, me_file)
    end
  end

  defp show_signup_welcome(socket, user, essentials_id, me_file) do
    token = new_user_finalize_token(socket, user)
    me_file = me_file || user.me_file
    me_file_id = me_file && me_file.id

    destination =
      ContentWelcome.resolve_destination(
        intent: socket.assigns[:signup_intent],
        path: socket.assigns[:content_return_to],
        origin_url: socket.assigns[:content_origin_url]
      )

    snapshot = ContentWelcome.snapshot(me_file)
    ads_loading? = is_integer(me_file_id) and not snapshot.ads_positive?

    if is_integer(me_file_id) do
      Qlarius.Wallets.MeFileStatsBroadcaster.subscribe_to_me_file_stats(me_file_id)
      send(self(), {:auth_sheet_welcome_watch, socket.assigns.id, me_file_id})
      kick_offer_matching(me_file_id)

      for {delay, settle?} <- [{750, false}, {2_000, false}, {5_000, false}, {8_000, true}] do
        Phoenix.LiveView.send_update_after(
          self(),
          __MODULE__,
          [
            id: socket.assigns.id,
            refresh_welcome_snapshot: true,
            settle_welcome_ads_loading: settle?
          ],
          delay
        )
      end
    end

    {:noreply,
     socket
     |> assign(:state, :signup_welcome)
     |> assign(:created_user_alias, user.alias)
     |> assign(:created_me_file_id, me_file_id)
     |> assign(:welcome_show_qai_card, false)
     |> assign(:welcome_snapshot, snapshot)
     |> assign(:welcome_ads_loading?, ads_loading?)
     |> assign(:welcome_destination, destination)
     |> assign(:welcome_return_to, ContentWelcome.destination_href(destination))
     |> assign(:welcome_handoff_blocked, false)
     |> assign(:welcome_handoff_fallback_url, nil)
     |> assign(:essentials_survey_id, essentials_id)
     |> assign(:verification_code_error, nil)
     |> assign(:finalize_error, nil)
     |> assign(:signup_error, nil)
     |> push_event("qadabra:finalize-auth", %{token: token, defer_reconnect: true})}
  end

  defp refresh_welcome_snapshot(socket, settle?) do
    case socket.assigns[:created_me_file_id] do
      id when is_integer(id) ->
        case Qlarius.Repo.get(Qlarius.YouData.MeFiles.MeFile, id) do
          %Qlarius.YouData.MeFiles.MeFile{} = me_file ->
            snapshot = ContentWelcome.snapshot(me_file)

            ads_loading? =
              cond do
                snapshot.ads_positive? -> false
                settle? -> false
                true -> socket.assigns[:welcome_ads_loading?] == true
              end

            socket
            |> assign(:welcome_snapshot, snapshot)
            |> assign(:welcome_ads_loading?, ads_loading?)

          _ ->
            if settle?, do: assign(socket, :welcome_ads_loading?, false), else: socket
        end

      _ ->
        if settle?, do: assign(socket, :welcome_ads_loading?, false), else: socket
    end
  end

  # Sync + reconcile are already Oban-enqueued at register; kick them again so
  # basic signup tags get live offers while the welcome sheet is still open.
  defp kick_offer_matching(me_file_id) when is_integer(me_file_id) do
    %{me_file_id: me_file_id}
    |> Qlarius.Jobs.SyncMeFileToTargetPopulationsWorker.new()
    |> Oban.insert()

    :ok
  rescue
    _ -> :ok
  end

  defp kick_offer_matching(_), do: :ok

  defp complete_content_welcome(socket, action) do
    action = ContentWelcome.sanitize_action(action)

    if action == "content" do
      SetupInvite.mark_skipped_setup(socket.assigns[:created_me_file_id])

      if socket.assigns[:dev_content_welcome_fixture?] do
        {:noreply, assign(socket, :welcome_handoff_blocked, false)}
      else
        {:noreply,
         socket
         |> assign(:welcome_handoff_blocked, false)
         |> assign(:state, :finalizing)
         |> push_event("qadabra:complete-auth-reconnect", %{navigate_to: nil})}
      end
    else
      destination = socket.assigns[:welcome_destination] || :none
      app_url = ContentWelcome.handoff_url(action, destination)

      {:noreply,
       socket
       |> assign(:welcome_handoff_blocked, false)
       |> assign(:welcome_handoff_fallback_url, app_url)
       |> push_event("qadabra:content-welcome-handoff", %{
         url: app_url,
         action: action
       })}
    end
  end

  defp content_welcome?(%Phoenix.LiveView.Socket{} = socket) do
    content_welcome?(socket.assigns)
  end

  defp content_welcome?(%{surface: surface, popup: popup}) do
    not (surface == :on_connect_page and popup != true)
  end

  defp content_welcome?(_), do: true

  defp finalize_new_user_to_destination(socket, user, me_file, essentials_id) do
    token = new_user_finalize_token(socket, user)
    ads? = matched_ads?(me_file)
    essentials? = essentials_open?(me_file)

    navigate_to =
      SignupIntent.destination(socket.assigns[:signup_intent],
        account: :new,
        ads_available: ads?,
        essentials_available: essentials?,
        essentials_path: SignupIntent.essentials_path(essentials_id)
      )

    {:noreply,
     socket
     |> assign(:state, :finalizing)
     |> assign(:created_user_alias, user.alias)
     |> assign(:signup_error, nil)
     |> push_event("qadabra:finalize-auth", %{token: token, defer_reconnect: true})
     |> push_event("qadabra:complete-auth-reconnect", %{navigate_to: navigate_to})
     |> tap(fn _ -> record_destination(socket, :new, ads?, essentials?) end)}
  end

  defp new_user_finalize_token(socket, user) do
    intent = socket.assigns[:signup_intent]

    FinalizeToken.sign(%{
      user_id: user.id,
      resume: socket.assigns.resume,
      surface: surface_to_string(socket.assigns.surface),
      intent_id: intent && intent["id"],
      return_to: intent && intent["return_to"]
    })
  end

  defp matched_ads?(%{id: id}) when is_integer(id) do
    Qlarius.Qai.Onboarding.live_ad_count(id) > 0
  rescue
    _ -> false
  end

  defp matched_ads?(_), do: false

  defp essentials_open?(%{id: id}) when is_integer(id) do
    progress = Qlarius.Qai.Onboarding.essentials_progress(id)
    is_integer(progress.survey_id) and progress.complete? == false
  rescue
    _ -> false
  end

  defp essentials_open?(_), do: false

  defp record_destination(socket, account, ads? \\ false, essentials? \\ false) do
    intent = socket.assigns[:signup_intent]

    Qlarius.Accounts.SignupEvents.record(:destination_restored, %{
      attempt_id: intent && intent["id"],
      surface: surface_to_string(socket.assigns.surface),
      action_class:
        SignupIntent.action_class(intent,
          account: account,
          ads_available: ads?,
          essentials_available: essentials?
        ),
      brand: intent && intent["brand"],
      account: Atom.to_string(account),
      sign_in: "code",
      rollout: Qlarius.Accounts.SignupRollout.group(intent && intent["id"]),
      outcome: "restored"
    })
  end

  defp task_first_direct?(socket) do
    seed =
      case socket.assigns[:signup_intent] do
        %{"id" => id} when is_binary(id) -> id
        _ -> nil
      end

    Qlarius.Accounts.SignupRollout.routing_for?(seed) and
      socket.assigns.surface == :on_connect_page and
      socket.assigns.popup != true
  end

  # --------------------------------------------------------------------
  # Sign-up step progression
  # --------------------------------------------------------------------

  defp advance_signup(%{assigns: %{state: :alias}} = socket) do
    if alias_ready?(socket.assigns) do
      assign(socket, :state, :data)
    else
      assign(socket, :alias_error, "Pick a name and number to build your alias.")
    end
  end

  defp advance_signup(%{assigns: %{state: :data}} = socket) do
    if data_step_ready?(socket.assigns) do
      assign(socket, :state, :confirm)
    else
      assign(socket, :signup_error, "Fill in birthdate, sex, and a valid zip code.")
    end
  end

  defp advance_signup(socket), do: socket

  defp retreat_signup(%{assigns: %{state: :data}} = socket),
    do: assign(socket, :state, :alias)

  defp retreat_signup(%{assigns: %{state: :confirm}} = socket),
    do: assign(socket, :state, :data)

  defp retreat_signup(%{assigns: %{state: :alias}} = socket),
    do: assign(socket, :state, :code)

  defp retreat_signup(%{assigns: %{state: :signup_intro}} = socket),
    do: assign(socket, :state, :code)

  defp retreat_signup(socket), do: socket

  # --------------------------------------------------------------------
  # User creation + in-place finalize
  # --------------------------------------------------------------------

  defp create_user_and_finalize(socket) do
    socket = assign(socket, :state, :creating)

    attrs = build_user_attrs(socket.assigns)
    referral_context = socket.assigns.referral_context
    referral_code = ReferralContext.code(referral_context)

    referral_opts = [
      source: ReferralContext.source(referral_context),
      source_id: ReferralContext.source_id(referral_context)
    ]

    ip = socket.assigns.client_ip
    surface = socket.assigns.surface

    case Accounts.register_new_user(attrs, referral_code, referral_opts) do
      {:ok, %{user: user, me_file: me_file}} ->
        AuditLog.log(:"register_new_user.allowed", %{
          user_id: user.id,
          alias: user.alias,
          ip: ip,
          surface: surface,
          referral_source: ReferralContext.source(socket.assigns.referral_context)
        })

        maybe_activate_dev_proxy(socket, user)
        finalize_new_user_with_welcome(socket, user, me_file)

      {:error, :me_file_tags, :sensitivity_notice_required, _} ->
        {:noreply, socket |> AuthSteps.init_notices() |> assign(:state, :data)}

      {:error, failed_step, _failed_value, _changes_so_far} ->
        # Intentionally NOT logging `failed_value` — it may contain
        # the raw changeset with the submitted phone / zip / etc.
        # `failed_step` is enough to aggregate on.
        AuditLog.log(:"register_new_user.denied", %{
          phone: socket.assigns.mobile_number,
          ip: ip,
          surface: surface,
          failed_step: failed_step
        })

        {:noreply,
         socket
         |> assign(:state, :confirm)
         |> assign(
           :signup_error,
           "We couldn't complete registration. Please double-check your details and try again."
         )}
    end
  end

  defp build_user_attrs(assigns) do
    date =
      Date.new!(
        String.to_integer(assigns.birthdate_year),
        String.to_integer(assigns.birthdate_month),
        String.to_integer(assigns.birthdate_day)
      )

    mobile_number =
      cond do
        DevProxySignup.omit_persisted_phone?(assigns.mobile_number) -> nil
        assigns.mobile_number == "" -> nil
        is_binary(assigns.mobile_number) -> format_phone(assigns.mobile_number)
        true -> nil
      end

    attrs = %{
      alias: assigns.alias,
      signup_acknowledgements:
        AuthSteps.signup_acknowledgements(assigns, assigns.surface || :auth_sheet),
      mobile_number: mobile_number,
      role: "user",
      date_of_birth: date,
      sex_trait_id: assigns.sex_trait_id,
      age_trait_id: assigns.age_trait_id,
      zip_code_trait_id: if(assigns.zip_lookup_valid, do: assigns.zip_lookup_trait.id, else: nil),
      home_zip: if(assigns.zip_lookup_valid, do: assigns.zip_lookup_input, else: nil)
    }

    case assigns[:true_user_id] do
      id when is_integer(id) -> Map.put(attrs, :true_user_id, id)
      _ -> attrs
    end
  end

  defp maybe_activate_dev_proxy(socket, user) do
    case socket.assigns[:true_user_id] do
      id when is_integer(id) -> Accounts.activate_proxy_user(id, user.id)
      _ -> :ok
    end
  end

  # --------------------------------------------------------------------
  # Sign-up assigns init
  # --------------------------------------------------------------------

  # Loads trait data + alias candidates the first time the sign-up flow
  # is entered. Skipped if already initialized (e.g. the visitor bounced
  # back to `:code` and re-verified).
  defp init_signup_assigns(%{assigns: %{signup_initialized: true}} = socket), do: socket

  defp init_signup_assigns(socket) do
    sex_options = load_sex_options()

    socket
    |> AuthSteps.init_notices()
    |> assign(:signup_initialized, true)
    |> assign(:base_names, AliasGenerator.generate_base_names(5))
    |> assign(:available_numbers, [])
    |> assign(:selected_base, nil)
    |> assign(:selected_number, nil)
    |> assign(:alias, "")
    |> assign(:alias_error, nil)
    |> assign(:sex_options, sex_options)
    |> assign(:sex_trait_id, nil)
    |> assign(:birthdate_year, "")
    |> assign(:birthdate_month, "")
    |> assign(:birthdate_day, "")
    |> assign(:birthdate_valid, false)
    |> assign(:birthdate_error, nil)
    |> assign(:calculated_age, nil)
    |> assign(:age_trait_id, nil)
    |> assign(:confirmation_checked, false)
    |> assign(:legal_confirmation_checked, false)
    # ZipCodeLookup reads `trait_in_edit.id` as the parent trait id.
    # Trait 4 is the zip-code parent trait; see `RegistrationLive`.
    |> assign(:trait_in_edit, %{id: 4})
    |> ZipCodeLookup.initialize_zip_lookup_assigns()
  end

  # Trait id `1` is the parent "sex" trait. We surface its children as
  # `%{id, name}` for `AuthSteps.data_step`/`confirm_step`. Mirrors
  # `RegistrationLive.load_sex_options/0`.
  defp load_sex_options do
    case Traits.get_trait_with_full_survey_data!(1) do
      {:ok, trait} ->
        Enum.map(trait.child_traits, fn child ->
          %{id: child.id, name: child.trait_name}
        end)

      _ ->
        []
    end
  end

  # --------------------------------------------------------------------
  # Validation helpers
  # --------------------------------------------------------------------

  defp validate_birthdate(socket) do
    year = socket.assigns.birthdate_year
    month = socket.assigns.birthdate_month
    day = socket.assigns.birthdate_day

    case QlariusWeb.BirthdateRules.evaluate(year, month, day,
           timezone: socket.assigns[:age_tag_timezone]
         ) do
      {:ok, age, age_trait_id} ->
        socket
        |> assign(:birthdate_valid, true)
        |> assign(:birthdate_error, nil)
        |> assign(:calculated_age, age)
        |> assign(:age_trait_id, age_trait_id)

      {:error, err, age} ->
        socket
        |> assign(:birthdate_valid, false)
        |> assign(:birthdate_error, err)
        |> assign(:calculated_age, age)
        |> assign(:age_trait_id, nil)
    end
  end

  defp alias_ready?(assigns) do
    assigns[:alias] not in [nil, ""] and is_nil(assigns[:alias_error])
  end

  defp data_step_ready?(assigns) do
    not AuthSteps.notice_pending?(assigns) and
      not is_nil(assigns[:sex_trait_id]) and assigns[:birthdate_valid] and
      not is_nil(assigns[:age_trait_id]) and assigns[:zip_lookup_valid]
  end

  defp can_complete?(assigns) do
    alias_ready?(assigns) and data_step_ready?(assigns) and assigns[:confirmation_checked] and
      assigns[:legal_confirmation_checked]
  end

  # --------------------------------------------------------------------
  # Misc helpers
  # --------------------------------------------------------------------

  defp dispatch_send_code(socket, formatted_phone, destination \\ nil) do
    sms_phone = destination || formatted_phone
    bypass = Application.get_env(:qlarius, :bypass_phone_verification, false)
    ip = socket.assigns.client_ip
    surface = socket.assigns.surface

    allowed_reply =
      {:noreply,
       socket
       |> assign(:state, :code)
       |> assign(:mobile_number_error, nil)
       |> assign(:verification_code, "")
       |> update(:code_sends, &(&1 + 1))}

    if bypass do
      AuditLog.log(:"send_code.allowed", %{
        phone: formatted_phone,
        ip: ip,
        surface: surface,
        bypass: true
      })

      allowed_reply
    else
      case Twilio.send_verification_code(sms_phone) do
        {:ok, _resp} ->
          AuditLog.log(:"send_code.allowed", %{
            phone: formatted_phone,
            ip: ip,
            surface: surface
          })

          allowed_reply

        {:error, _reason} ->
          AuditLog.log(:"send_code.denied", %{
            phone: formatted_phone,
            ip: ip,
            surface: surface,
            reason: :twilio_error
          })

          {:noreply,
           socket
           |> assign(:mobile_number_error, "Couldn't send code. Try again.")
           |> assign(:pending_carrier_info, nil)}
      end
    end
  end

  defp maybe_gate_send_code(socket, formatted_phone) do
    if Twilio.carrier_gate_enforced?() do
      gate_unknown_phone_send(socket, formatted_phone)
    else
      dispatch_send_code(socket, formatted_phone)
    end
  end

  defp gate_unknown_phone_send(socket, formatted_phone) do
    case PhoneCarrierRejections.active_block_for_phone(formatted_phone) do
      %PhoneCarrierRejection{user_message: msg} ->
        message =
          if msg in [nil, ""],
            do: default_carrier_rejection_user_message(),
            else: msg

        {:noreply,
         socket
         |> assign(:state, :carrier_rejected)
         |> assign(:carrier_rejection_message, message)}

      nil ->
        case AuthCtx.get_user_by_phone(formatted_phone) do
          nil ->
            case Twilio.validate_carrier(formatted_phone) do
              {:ok, carrier_info} ->
                socket
                |> assign(:pending_carrier_info, carrier_info)
                |> dispatch_send_code(formatted_phone)

              {:error, reason, message} ->
                _ = record_carrier_rejection(socket, formatted_phone, reason, message)

                {:noreply,
                 socket
                 |> assign(:state, :carrier_rejected)
                 |> assign(:carrier_rejection_message, message)}
            end

          _existing ->
            dispatch_send_code(socket, formatted_phone)
        end
    end
  end

  defp default_carrier_rejection_user_message do
    "This mobile number is not eligible for sign-in with Qadabra right now."
  end

  defp record_carrier_rejection(socket, formatted_phone, reason, message) do
    {snapshot, line, carrier, country, mcc, mnc} =
      case Twilio.lookup_phone_carrier(formatted_phone) do
        {:ok, info} ->
          snap = %{
            "type" => info.type,
            "carrier_name" => info.carrier_name,
            "country_code" => info.country_code,
            "valid" => info.valid,
            "mobile_country_code" => info.mobile_country_code,
            "mobile_network_code" => info.mobile_network_code,
            "national_format" => info.national_format,
            "error_code" => info.error_code
          }

          {snap, info.type, info.carrier_name, info.country_code, info.mobile_country_code,
           info.mobile_network_code}

        _ ->
          {%{}, nil, nil, nil, nil, nil}
      end

    PhoneCarrierRejections.record_rejection(%{
      phone_number: formatted_phone,
      rejection_reason: to_string(reason),
      user_message: message,
      line_type: line,
      carrier_name: carrier,
      country_code: country,
      mobile_country_code: mcc,
      mobile_network_code: mnc,
      lookup_snapshot: snapshot,
      client_ip: socket.assigns.client_ip,
      surface: surface_to_string(socket.assigns.surface)
    })
  end

  # Hammer rate-limit key per-phone per-kind. Falls back to the
  # component DOM id when the visitor hasn't yet entered a phone (which
  # shouldn't happen since they've already verified OTP by the time they
  # can regenerate, but defensive in any case).
  defp regenerate_key(kind, socket) do
    phone =
      case socket.assigns[:mobile_number] do
        phone when is_binary(phone) and phone != "" ->
          String.replace(phone, ~r/\D/, "")

        _ ->
          socket.assigns.id
      end

    "auth_sheet_regenerate_#{kind}:#{phone}"
  end

  defp format_phone(nil), do: ""
  defp format_phone("+" <> _ = p), do: p
  defp format_phone(p) when is_binary(p), do: "+1" <> String.replace(p, ~r/\D/, "")
  defp format_phone(_), do: ""

  # Explicit whitelist — never `String.to_atom/1` untrusted input
  # (the reason comes through a client-pushed event).
  defp classify_finalize_reason("rate_limited"), do: :rate_limited
  defp classify_finalize_reason("token_expired"), do: :token_expired
  defp classify_finalize_reason("token_replayed"), do: :token_replayed
  defp classify_finalize_reason("invalid_token"), do: :token_invalid
  defp classify_finalize_reason("missing_token"), do: :missing_token
  defp classify_finalize_reason("network"), do: :client_network
  defp classify_finalize_reason("forbidden"), do: :forbidden
  defp classify_finalize_reason(_), do: :unknown

  # Runs the two `send_code` rate-limit gates and collapses the result
  # into `:ok` or a `{:denied, reason, retry_after_s}` tuple the
  # handler can match on for user-messaging + audit logging.
  defp rate_check_send_code(formatted_phone, ip) do
    case RateLimit.check_send_code_per_phone(formatted_phone) do
      {:error, {:rate_limited, retry_after_s}} ->
        {:denied, :phone_limit, retry_after_s}

      :ok ->
        case RateLimit.check_send_code_per_ip(ip) do
          {:error, {:rate_limited, retry_after_s}} -> {:denied, :ip_limit, retry_after_s}
          :ok -> :ok
        end
    end
  end

  defp humanize_retry_after(seconds) when seconds < 60 * 60, do: "#{div(seconds, 60)} minutes"
  defp humanize_retry_after(_), do: "an hour"

  # `assigns.mobile_number` uses `AuthSteps.format_phone_number/1` (`###-###-####`).
  # OTP + Twilio paths use `format_phone/1` / `valid_phone_shape?/1`, which strip
  # non-digits first.

  defp valid_phone_shape?(nil), do: false

  defp valid_phone_shape?(phone) when is_binary(phone) do
    digits = String.replace(phone, ~r/\D/, "")
    byte_size(digits) == 10
  end

  defp valid_phone_shape?(_), do: false

  defp surface_to_string(nil), do: nil
  defp surface_to_string(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp surface_to_string(str) when is_binary(str), do: str
  defp surface_to_string(_), do: nil

  # Environment-aware main-app URLs for the iframe break-out interstitial:
  # `https://qadabra.app/...` in production, `https://localhost:4001/...`
  # in dev (see `:public_app_host` / `:public_app_scheme` config).
  defp connect_url(opts) do
    base = Qlarius.Qlink.Urls.public_app_url("/connect")

    query =
      []
      |> then(fn q -> if opts[:popup], do: Keyword.put(q, :popup, "1"), else: q end)
      |> then(fn q ->
        case ContentWelcome.sanitize_origin_url(opts[:origin_url]) do
          nil -> q
          url -> Keyword.put(q, :origin_url, url)
        end
      end)
      |> then(fn q ->
        case ContentWelcome.content_return_path(nil, opts[:return_to]) do
          nil -> q
          path -> Keyword.put(q, :return_to, path)
        end
      end)
      |> URI.encode_query()

    if query == "", do: base, else: base <> "?" <> query
  end

  # Bare host for user-facing copy ("Connect at qadabra.app").
  defp public_app_host_label do
    Qlarius.Qlink.Urls.public_app_origin()
    |> URI.parse()
    |> Map.get(:host)
    |> Kernel.||("qadabra.app")
  end

  # Phone + code steps only (not signup / iframe / etc.).
  defp powered_by_qadabra_footer do
    assigns = %{}

    ~H"""
    <div class="mt-2 flex flex-col items-center gap-1 border-t border-base-content/[0.07] pt-5">
      <span class="text-[10px] font-medium text-base-content/45 -mb-1">
        Powered by
      </span>
      <img
        src="/images/qadabra_full_gray_opt.svg"
        alt="Qadabra"
        class="h-4.5 w-auto max-w-[5.25rem] object-contain ml-1"
      />
    </div>
    """
  end

  # --------------------------------------------------------------------
  # Render
  # --------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="AuthFinalize"
      data-auth-sheet="true"
      data-auth-popup={to_string(@popup == true)}
    >
      <%= if @modal_overlay_visible do %>
        <div
          id={"#{@id}-iframe-probe"}
          phx-hook="IframeDetect"
          phx-target={@myself}
          class="hidden"
        />

        <div
          class={[
            "fixed inset-0 flex justify-center max-md:items-end md:items-center md:p-4",
            @overlay_z_class
          ]}
          id={"#{@id}-scroll-lock"}
          phx-hook="BodyScrollLock"
          data-body-scroll-lock="true"
        >
          <%!-- Backdrop --%>
          <div
            id={"#{@id}-backdrop"}
            class={[
              "absolute inset-0",
              @backdrop_class,
              if(@modal_exiting,
                do: "animate-auth-sheet-backdrop-out",
                else: "animate-auth-sheet-backdrop"
              )
            ]}
            phx-click={close_action(assigns)}
          />

          <%!--
            Sheet / modal card. Bottom-sheet on narrow viewports so the
            long sign-up steps have room to scroll; centered dialog on
            md+. `max-h-[90vh]` + inner `overflow-y-auto` keeps the
            card itself bounded to the viewport while the content scrolls.
            Enter animation matches qlink modals (fade + slight motion).
          --%>
          <div
            class={[
              "sheet-surface relative flex w-full max-h-[90vh] flex-col overflow-hidden shadow-2xl md:max-w-lg",
              @panel_radius_class,
              @panel_border_class,
              if(@modal_exiting,
                do: "animate-auth-sheet-panel-out",
                else: "animate-auth-sheet-panel"
              )
            ]}
            phx-window-keydown={close_action(assigns)}
            phx-key="escape"
          >
            <button
              type="button"
              phx-click={close_action(assigns)}
              class="auth-close"
              aria-label="Close"
            >
              <.icon name="hero-x-mark" class="h-5 w-5" />
            </button>

            <div class="p-6 md:p-8 overflow-y-auto">
              {render_state(assigns)}
            </div>
          </div>
        </div>
      <% end %>
    </div>
    """
  end

  # Switch off the current component state. Each branch is an independent
  # render fragment; we deliberately avoid `<.live_component>` nesting
  # so the sheet stays one atomic component.
  defp render_state(%{in_iframe: true} = assigns) do
    origin = assigns[:content_origin_url]

    assigns =
      assigns
      |> assign(:popup_connect_url, connect_url(popup: true, origin_url: origin))
      |> assign(:fallback_connect_url, connect_url(origin_url: origin))

    ~H"""
    <div class="space-y-5 text-center">
      <div>
        <h2 class="text-2xl font-bold dark:text-white">Connect at Qadabra</h2>
        <p class="mt-2 text-base-content/70">
          This widget is embedded, so we open Qadabra to connect with your mobile number.
          New and returning users use the same short flow. With the browser extension
          installed, connect can happen automatically next time.
        </p>
      </div>

      <button
        type="button"
        id={"#{@id}-auth-popup"}
        phx-hook="AuthPopup"
        data-auth-url={@popup_connect_url}
        data-fallback-url={@fallback_connect_url}
        class="auth-cta w-full"
      >
        <.icon name="hero-arrow-top-right-on-square" class="w-4 h-4" />
        Connect at {public_app_host_label()}
      </button>

      <p class="text-xs text-base-content/50">
        Prefer silent auto-connect?
        <a
          href="https://chromewebstore.google.com/detail/mhedmgbdabpgflgijpkabcdnkpncbdgp"
          target="_blank"
          rel="noopener"
          class="font-medium text-widget-800 hover:underline"
        >
          Install the browser extension
        </a>
      </p>
    </div>
    """
  end

  defp render_state(%{state: :carrier_rejected} = assigns) do
    ~H"""
    <div class="space-y-5">
      <AuthSteps.phone_carrier_blocked_panel
        message={@carrier_rejection_message || ""}
        mobile_number={@mobile_number}
        target={@myself}
      />
    </div>
    """
  end

  defp render_state(%{state: :phone} = assigns) do
    assigns =
      assign(
        assigns,
        :header_logo,
        connect_brand_header_logo(assigns.connect_brand)
      )

    ~H"""
    <div class="space-y-5">
      <div class="flex flex-col items-center gap-0 text-center">
        <div class="mb-4 md:mb-5">
          <img
            id={"#{@id}-sheet-brand-logo"}
            src={@header_logo.src}
            alt={@header_logo.alt}
            class={@header_logo.class}
          />
        </div>
        <h2 class="text-2xl font-bold text-widget-900 md:text-3xl dark:text-white">
          Connect via mobile
        </h2>
        <p class="mt-1.5 text-sm text-base-content/70 md:text-base">
          Enter your mobile number to receive a 6-digit code.
        </p>
        <%!-- Ignored so typing the number (phx-change re-renders) doesn't close it --%>
        <details id={"#{@id}-new-here"} phx-update="ignore" class="auth-more group mt-2">
          <summary class="auth-more__toggle">
            New here? <span class="font-normal underline underline-offset-4">More info</span>
            <.icon
              name="hero-chevron-down-mini"
              class="h-4 w-4 transition-transform group-open:rotate-180"
            />
          </summary>
          <p class="auth-more__body">
            Your US mobile number is all you need to activate. Takes 2 minutes or less. Your new wallet comes preloaded with $3.00+ to spend on tiqits, on us.
          </p>
        </details>
      </div>

      <.form
        for={%{}}
        phx-submit="send_code"
        phx-target={@myself}
        autocomplete="off"
        class="space-y-4"
      >
        <div class="w-full">
          <label for={"#{@id}-phone-input"} class="auth-label">Mobile number</label>
          <div class={["auth-entry__field", @mobile_number_error && "is-error"]}>
            <.icon name="hero-device-phone-mobile" class="auth-entry__icon" />
            <input
              type="text"
              name="value"
              id={"#{@id}-phone-input"}
              value={@mobile_number}
              phx-hook="AuthSheetPhone"
              inputmode="tel"
              autocomplete="tel"
              maxlength="12"
              placeholder="555-123-4567"
              class="auth-entry__input"
              aria-invalid={if @mobile_number_error, do: "true"}
            />
          </div>
          <p :if={@mobile_number_error} class="auth-entry__error">
            <.icon name="hero-exclamation-circle" class="h-4 w-4 shrink-0" />
            {@mobile_number_error}
          </p>
        </div>

        <button
          type="submit"
          class="auth-cta w-full"
          disabled={not valid_phone_shape?(@mobile_number)}
        >
          Send code
        </button>
      </.form>

      {powered_by_qadabra_footer()}
    </div>
    """
  end

  defp render_state(%{state: :code} = assigns) do
    assigns =
      assign(
        assigns,
        :header_logo,
        connect_brand_header_logo(assigns.connect_brand)
      )

    ~H"""
    <div class="space-y-5">
      <div class="flex flex-col items-center gap-0 text-center">
        <div class="mb-4 md:mb-5">
          <img
            id={"#{@id}-sheet-brand-logo"}
            src={@header_logo.src}
            alt={@header_logo.alt}
            class={@header_logo.class}
          />
        </div>
        <h2 class="text-2xl font-bold text-widget-900 md:text-3xl dark:text-white">
          Enter your code
        </h2>
        <p class="mt-1.5 text-sm text-base-content/70 md:text-base">
          We sent a 6-digit code to
          <span class="whitespace-nowrap font-semibold text-widget-900 dark:text-white">
            {AuthSteps.format_phone_number(@mobile_number)}
          </span>
        </p>
      </div>

      <%= if @finalize_error do %>
        <div
          role="alert"
          class="mx-auto flex w-full max-w-xl gap-2 rounded-lg border border-widget-300 bg-widget-100 px-3 py-2 text-left text-sm text-widget-900"
        >
          <.icon name="hero-exclamation-triangle" class="w-5 h-5 shrink-0 text-widget-700" />
          <span>{@finalize_error}</span>
        </div>
      <% end %>

      <div class="mx-auto w-full max-w-md">
        <QlariusWeb.Components.CustomComponentsMobile.otp_input
          id={"#{@id}-otp"}
          value={@verification_code}
          error={@verification_code_error}
          verify_event="verify_code"
          update_event="update_verification_code"
          widget_theme={true}
        />
      </div>

      <%!-- The code verifies itself once six digits are in, so these stay quiet --%>
      <div class="flex items-center justify-center gap-1">
        <%!-- Held for 30s after each send (ResendCountdown); the server limit still applies --%>
        <button
          id={"#{@id}-resend-#{@code_sends}"}
          type="button"
          phx-click="send_code"
          phx-target={@myself}
          phx-hook="ResendCountdown"
          data-seconds="30"
          data-label="Resend code"
          class="auth-link disabled:cursor-default disabled:text-base-content/45 disabled:hover:bg-transparent"
        >
          Resend code
        </button>
        <span class="text-base-content/25" aria-hidden="true">·</span>
        <button
          type="button"
          phx-click="back_to_phone"
          phx-target={@myself}
          title="Use a different mobile number"
          class="auth-link"
        >
          Different number
        </button>
      </div>
      <p :if={@mobile_number_error} class="auth-entry__error -mt-2 justify-center" role="alert">
        <.icon name="hero-exclamation-circle" class="h-4 w-4 shrink-0" />
        {@mobile_number_error}
      </p>

      {powered_by_qadabra_footer()}
    </div>
    """
  end

  defp render_state(%{state: :finalizing} = assigns) do
    ~H"""
    <div class="space-y-5 text-center py-6">
      <div class="flex justify-center">
        <span class="loading loading-spinner loading-lg text-widget-700"></span>
      </div>
      <div>
        <h2 class="text-xl md:text-2xl font-bold dark:text-white">Signing you in…</h2>
        <p class="mt-1 text-sm text-base-content/70">Hang tight, this only takes a second.</p>
      </div>
    </div>
    """
  end

  defp render_state(%{state: :signup_intro} = assigns) do
    ~H"""
    <div class="space-y-5">
      <AuthSteps.signup_intro_panel
        mobile_number={@mobile_number}
        target={@myself}
        intro_context={@intro_context}
      />
    </div>
    """
  end

  defp render_state(%{state: :alias} = assigns) do
    ~H"""
    <div class="space-y-5">
      <AuthSteps.signup_progress_bar step={:alias} />

      <AuthSteps.alias_picker
        alias={@alias}
        alias_error={@alias_error}
        base_names={@base_names}
        available_numbers={@available_numbers}
        selected_base={@selected_base}
        selected_number={@selected_number}
        target={@myself}
      />

      <.signup_nav
        target={@myself}
        show_back={false}
        next_disabled={not alias_ready?(assigns)}
      />
    </div>
    """
  end

  defp render_state(%{state: :data} = assigns) do
    ~H"""
    <div class="space-y-5">
      <AuthSteps.signup_progress_bar step={:data} />

      <AuthSteps.data_step
        signup_scores={@signup_scores}
        notice_seen_at={@notice_seen_at}
        sex_trait_id={@sex_trait_id}
        sex_options={@sex_options}
        birthdate_year={@birthdate_year}
        birthdate_month={@birthdate_month}
        birthdate_day={@birthdate_day}
        birthdate_valid={@birthdate_valid}
        birthdate_error={@birthdate_error}
        calculated_age={@calculated_age}
        zip_lookup_input={@zip_lookup_input}
        zip_lookup_valid={@zip_lookup_valid}
        zip_lookup_error={@zip_lookup_error}
        zip_lookup_trait={@zip_lookup_trait}
        target={@myself}
      />

      <.signup_nav
        :if={!AuthSteps.notice_pending?(assigns)}
        target={@myself}
        back_label="Back"
        next_disabled={not data_step_ready?(assigns)}
      />
    </div>
    """
  end

  defp render_state(%{state: :confirm} = assigns) do
    ~H"""
    <div class="space-y-5">
      <AuthSteps.signup_progress_bar step={:confirm} />

      <%= if @signup_error do %>
        <div
          role="alert"
          class="flex gap-2 rounded-lg border border-error/40 bg-error/5 px-3 py-2 text-sm text-error"
        >
          <.icon name="hero-x-circle" class="w-5 h-5 shrink-0" />
          <span>{@signup_error}</span>
        </div>
      <% end %>

      <AuthSteps.confirm_step
        mobile_number={@mobile_number}
        alias={@alias}
        sex_trait_id={@sex_trait_id}
        sex_options={@sex_options}
        birthdate_year={@birthdate_year}
        birthdate_month={@birthdate_month}
        birthdate_day={@birthdate_day}
        calculated_age={@calculated_age}
        zip_lookup_trait={@zip_lookup_trait}
        referral_code={ReferralContext.code(@referral_context) || ""}
        show_referral_code={not is_nil(@referral_context)}
        confirmation_checked={@confirmation_checked}
        legal_confirmation_checked={@legal_confirmation_checked}
        can_complete={can_complete?(assigns)}
        target={@myself}
      />

      <div class="flex flex-col gap-2 pt-2 sm:flex-row sm:items-center sm:gap-3">
        <button
          type="button"
          phx-click="signup_back"
          phx-target={@myself}
          class="btn-widget-ghost btn-md order-2 min-h-11 w-full rounded-full text-sm sm:order-1 sm:flex-1"
        >
          Back
        </button>
        <button
          type="button"
          phx-click="submit_signup"
          phx-target={@myself}
          class="auth-cta order-1 w-full sm:order-2 sm:flex-1"
          disabled={not can_complete?(assigns)}
        >
          Create account
        </button>
      </div>
    </div>
    """
  end

  defp render_state(%{state: :creating} = assigns) do
    ~H"""
    <div class="space-y-5 text-center py-6">
      <div class="flex justify-center">
        <span class="loading loading-spinner loading-lg text-widget-700"></span>
      </div>
      <div>
        <h2 class="text-xl md:text-2xl font-bold dark:text-white">Creating your account…</h2>
        <p class="mt-1 text-sm text-base-content/70">Setting up your MeFile and wallet.</p>
      </div>
    </div>
    """
  end

  defp render_state(%{state: :signup_welcome} = assigns) do
    welcome_context =
      if assigns.surface == :on_connect_page and not assigns.popup do
        :direct
      else
        :embedded
      end

    essentials_href =
      case assigns.essentials_survey_id do
        id when is_integer(id) -> "/me_file_builder?survey_id=#{id}"
        _ -> "/me_file_builder"
      end

    assigns =
      assigns
      |> assign(:welcome_context, welcome_context)
      |> assign(:essentials_href, essentials_href)

    ~H"""
    <AuthSteps.signup_welcome_panel
      alias={@created_user_alias || @alias}
      welcome_context={@welcome_context}
      connect_brand={@connect_brand}
      essentials_href={@essentials_href}
      show_qai_card={@welcome_show_qai_card}
      welcome_snapshot={@welcome_snapshot}
      ads_loading={@welcome_ads_loading?}
      handoff_blocked={@welcome_handoff_blocked}
      handoff_fallback_url={@welcome_handoff_fallback_url}
      target={@myself}
    />
    """
  end

  defp close_action(%{state: :signup_welcome, myself: myself} = assigns) do
    if content_welcome?(assigns) do
      JS.push("complete_welcome", value: %{action: "content"}, target: myself)
    else
      JS.push("complete_welcome", target: myself)
    end
  end

  defp close_action(%{on_cancel: on_cancel}), do: on_cancel

  # --------------------------------------------------------------------
  # Sub-components: nav
  # --------------------------------------------------------------------

  attr :target, :any, required: true
  attr :show_back, :boolean, default: true
  attr :back_label, :string, default: "Back"
  attr :back_title, :string, default: nil
  attr :next_disabled, :boolean, default: false

  defp signup_nav(assigns) do
    ~H"""
    <div class="flex flex-col gap-2 pt-2 sm:flex-row sm:items-center sm:gap-3">
      <button
        :if={@show_back}
        type="button"
        phx-click="signup_back"
        phx-target={@target}
        title={@back_title}
        class="btn-widget-ghost btn-md order-2 min-h-11 w-full min-w-0 rounded-full text-sm sm:order-1 sm:flex-1"
      >
        {@back_label}
      </button>
      <button
        type="button"
        phx-click="signup_next"
        phx-target={@target}
        class={[
          "auth-cta",
          if(@show_back,
            do: "order-1 w-full sm:order-2 sm:flex-1",
            else: "w-full"
          )
        ]}
        disabled={@next_disabled}
      >
        Next
      </button>
    </div>
    """
  end
end
