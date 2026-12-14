defmodule Qlarius.Jobs.SendQaiCheckInWorker do
  @moduledoc """
  Periodic anti-dormancy check-in worker for Qai Messages.

  Keeps MeFiles from going completely dormant by sending compelling,
  zero-LLM-cost value check-ins (unfinished onboarding milestones, stale/warning
  tags, high-demand unanswered tags, or periodic fresh-profile pulses) while
  strictly honoring:

    * Active connections only (`PAUSE` and `STOP` are always respected)
    * Active proxy persona isolation (`[Proxy: @alias]` footer on `true_user` phone)
    * User's local preferred/quiet hours and `qai_messages` notification preference
    * Shared `Messaging.daily_proactive_limit()` budget
    * Escalating polite backoff on unanswered check-ins (4d/7d -> 14d -> 30d -> 60d cap),
      which immediately resets as soon as the user replies
    * Never doubling up when live Sponster ads are already ready (owned by
      `SendHourlyQaiAdAlertsWorker`) or on the same day as another message
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query
  require Logger

  alias Qlarius.Accounts.User
  alias Qlarius.DateTime, as: QlariusDateTime
  alias Qlarius.Notifications
  alias Qlarius.Onboarding.SetupPause
  alias Qlarius.Qai.{Message, Messaging, Onboarding, Sessions, TagIntegrity, TagPriorities}
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Repo

  @onboarding_quiet_days 3
  @maintenance_quiet_days 14
  @pulse_quiet_days 30
  @default_preferred_hours [10, 17]

  @impl Oban.Worker
  def perform(%Oban.Job{} = job) do
    now = parse_now(job.args["now"])
    remaining_budget = max(Messaging.daily_proactive_limit() - proactive_sent_today(now), 0)

    if remaining_budget == 0 do
      Logger.info("[QaiCheckIn] Daily proactive cap reached, skipping")
      {:ok, %{sent: 0, skipped: 0, capped: true}}
    else
      connections = Messaging.list_active_connections()

      {sent, skipped, failed} =
        Enum.reduce(connections, {0, 0, 0}, fn conn, {s, sk, f} ->
          if s >= remaining_budget do
            {s, sk + 1, f}
          else
            case maybe_check_in(conn, now) do
              {:ok, :sent} -> {s + 1, sk, f}
              {:ok, _reason} -> {s, sk + 1, f}
              {:error, _reason} -> {s, sk, f + 1}
            end
          end
        end)

      Logger.info("[QaiCheckIn] Completed: sent=#{sent}, skipped=#{skipped}, failed=#{failed}")
      {:ok, %{sent: sent, skipped: skipped, failed: failed}}
    end
  end

  defp maybe_check_in(%Connection{me_file: %{user: %User{} = active_user} = me_file} = conn, now) do
    true_user = resolve_true_user(active_user)
    current_persona = User.active_proxy_user_or_self(true_user)
    pref = Notifications.get_preference(me_file.id, "qai_messages", "ad_count")

    cond do
      current_persona.id != active_user.id ->
        {:ok, :inactive_proxy}

      not eligible_for_checkin?(conn, true_user, active_user, pref, now) ->
        {:ok, :not_eligible}

      Onboarding.live_ad_count(me_file.id) > 0 ->
        # Live Sponster ad alerts take precedence via SendHourlyQaiAdAlertsWorker.
        {:ok, :live_ads_take_precedence}

      true ->
        case select_compelling_checkin(conn, me_file, true_user, active_user, now) do
          nil ->
            {:ok, :nothing_due}

          {kind, onboarding?, body} ->
            deliver_checkin(conn, true_user, active_user, me_file, kind, onboarding?, body, now)
        end
    end
  end

  defp maybe_check_in(_conn, _now), do: {:ok, :missing_user}

  def eligible_for_checkin?(%Connection{} = conn, true_user, active_user, pref, now) do
    tz = active_user.timezone || true_user.timezone || "America/New_York"
    user_local_hour = QlariusDateTime.current_hour_in_timezone(tz)
    state = conn.onboarding_state || %{}

    preferred_hours =
      case pref do
        %{preferred_hours: hours} when is_list(hours) and hours != [] -> hours
        _ -> @default_preferred_hours
      end

    pref_enabled? = if is_nil(pref), do: true, else: pref.enabled == true
    quiet_start = if is_nil(pref), do: ~T[22:00:00], else: pref.quiet_hours_start
    quiet_end = if is_nil(pref), do: ~T[07:00:00], else: pref.quiet_hours_end

    Connection.active?(conn) and
      pref_enabled? and
      is_binary(true_user.mobile_number_encrypted) and
      true_user.mobile_number_encrypted != "" and
      not in_future?(conn.paused_until, now) and
      not in_future?(conn.backoff_until, now) and
      not iso_in_future?(Map.get(state, "checkin_backoff_until"), now) and
      user_local_hour in preferred_hours and
      not in_quiet_hours?(user_local_hour, quiet_start, quiet_end)
  end

  def select_compelling_checkin(conn, me_file, true_user, active_user, now) do
    days_quiet = days_since_last_activity(conn, now)
    eval = Onboarding.evaluate(me_file, connection: conn, true_user: true_user)
    unanswered = Map.get(conn.onboarding_state || %{}, "checkin_unanswered", 0)
    footer = checkin_footer(unanswered)

    cond do
      days_quiet >= @onboarding_quiet_days and
        eval.status in ["in_progress", "deferred"] and
        has_unfinished_onboarding?(eval) and
          not SetupPause.connection_paused?(conn, now) ->
        build_onboarding_checkin(active_user.alias, eval, footer)

      days_quiet >= @maintenance_quiet_days and
          not SetupPause.connection_paused?(conn, now) ->
        build_maintenance_checkin(active_user.alias, me_file, eval, days_quiet, footer)

      true ->
        nil
    end
  end

  defp has_unfinished_onboarding?(eval) do
    not eval.essentials.complete? or
      eval.tags.count < eval.tags.goal or
      Map.get(eval.steps, "notifications") == "pending" or
      Map.get(eval.steps, "referrals") == "pending" or
      Map.get(eval.steps, "install_app") == "pending"
  end

  defp build_onboarding_checkin(user_alias, eval, footer) do
    cond do
      not eval.essentials.complete? ->
        survey_line =
          if is_binary(eval.essentials.survey_url),
            do: "\n#{eval.essentials.survey_url}",
            else: ""

        {:onboarding_essentials, true,
         "Hey #{user_alias} — quick check-in! Finishing your #{eval.essentials.survey_name} tags (#{eval.essentials.remaining} left) is the fastest way to unlock more paying Sponster ads. Want to knock out a couple here or tap above in the app?#{footer}#{survey_line}"}

      eval.tags.count < eval.tags.goal ->
        {:onboarding_tag_goal, true,
         "Hey #{user_alias} — you're at #{eval.tags.count}/#{eval.tags.goal} MeFile tags! Getting to #{eval.tags.goal} helps attract more relevant Sponster offers. Want me to pick a few high-value ones here, or tap empty tags in MeFile Builder?#{footer}\n#{eval.tags.mefile_url}"}

      Map.get(eval.steps, "notifications") == "pending" ->
        {:onboarding_notifications, true,
         "Hey #{user_alias} — quick tip: turning on notifications gives you a heads-up the moment fresh Sponster ads match your MeFile so you grab them before campaigns fill up. You can also tell me your preferred hours right here.#{footer}\n#{eval.notifications.url}"}

      Map.get(eval.steps, "referrals") == "pending" ->
        {:onboarding_referrals, true,
         "Hey #{user_alias} — quick way to grow your wallet passively: share your Qadabra referral link with friends and you'll earn a bonus every time they collect Sponster ads.#{footer}\n#{eval.referrals.url}"}

      Map.get(eval.steps, "install_app") == "pending" ->
        {:onboarding_install_app, true,
         "Hey #{user_alias} — quick tip: adding Qadabra to your Home Screen makes grabbing Sponster ads and updating your MeFile 1-tap easy.#{footer}\n#{eval.install_app.url}"}

      true ->
        nil
    end
  end

  defp build_maintenance_checkin(user_alias, me_file, _eval, days_quiet, footer) do
    warnings = TagIntegrity.warnings_for_me_file(me_file.id, url_style: :absolute, limit: 3)

    cond do
      warnings != [] ->
        first = hd(warnings)

        url =
          if first.status == :red, do: public_url("/go/warnings"), else: public_url("/go/review")

        {:integrity_refresh, false,
         "Hey #{user_alias} — quick MeFile tune-up: #{length(warnings)} #{if length(warnings) == 1, do: "tag is", else: "tags are"} ready for a quick refresh (like #{first.trait_name}) so you keep qualifying for top Sponster offers. Want to confirm here or tap above?#{footer}\n#{url}"}

      true ->
        high_value =
          TagPriorities.unanswered_priority_traits(me_file.id,
            only_high_value: true,
            limit: 2,
            url_style: :absolute
          )

        case high_value.traits do
          [first | rest] ->
            names =
              [first | rest]
              |> Enum.map_join(" or ", & &1.name)

            {:high_demand_tags, false,
             "Hey #{user_alias} — advertisers are actively matching tags like #{names} right now. Reply anytime if you want me to add a quick tag for you, or tap MeFile Builder below!#{footer}\n#{public_url("/go/mefile")}"}

          [] when days_quiet >= @pulse_quiet_days ->
            {:profile_pulse, false,
             "Hey #{user_alias} — checking in! Anything new lately (upcoming purchases, travel, dining, or life updates)? Keeping your MeFile fresh helps bring in the most relevant Sponster offers.#{footer}"}

          _ ->
            nil
        end
    end
  end

  defp deliver_checkin(conn, true_user, active_user, me_file, kind, onboarding?, clean_body, now) do
    if SetupPause.connection_paused?(conn, now) do
      {:ok, :setup_deferred}
    else
      send_checkin(conn, true_user, active_user, me_file, kind, onboarding?, clean_body, now)
    end
  end

  defp send_checkin(conn, true_user, active_user, me_file, kind, onboarding?, clean_body, now) do
    outbound_messages =
      Messaging.prepare_outbound_messages(clean_body, true_user, active_user)

    case Messaging.send_outbound_messages(true_user.mobile_number_encrypted, outbound_messages) do
      {:ok, meta} ->
        {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

        {:ok, msg} =
          Sessions.add_message(session, "assistant", clean_body,
            external_id: meta[:external_id],
            delivery_status: meta[:status],
            metadata: %{"kind" => "qai_checkin", "checkin_type" => to_string(kind)}
          )

        {:ok, _} = Onboarding.record_checkin_sent(conn, kind, now, onboarding?: onboarding?)
        Messaging.broadcast_session_updated(session.id, msg)
        {:ok, :sent}

      {:error, reason} ->
        Logger.error(
          "[QaiCheckIn] Failed to send #{kind} for me_file #{me_file.id}: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  defp checkin_footer(unanswered) when unanswered >= 2 do
    " (Text Later, PAUSE, or STOP anytime.)"
  end

  defp checkin_footer(_), do: " (Text 'Later' anytime if now's not ideal.)"

  defp days_since_last_activity(%Connection{} = conn, now) do
    latest =
      [conn.last_inbound_at, conn.last_outbound_at, conn.connected_at]
      |> Enum.reject(&is_nil/1)
      |> case do
        [] -> now
        dates -> Enum.max(dates, DateTime)
      end

    max(div(DateTime.diff(now, latest, :second), 86_400), 0)
  end

  defp proactive_sent_today(now) do
    day_start = DateTime.new!(DateTime.to_date(now), ~T[00:00:00], "Etc/UTC")

    from(m in Message,
      where:
        m.inserted_at >= ^day_start and
          fragment("?->>'kind' IN ('sponster_ad_alert', 'qai_checkin')", m.metadata),
      select: count(m.id)
    )
    |> Repo.one()
  end

  defp resolve_true_user(%User{} = active_user) do
    from(u in User,
      join: pu in Qlarius.Accounts.UserProxy,
      on: pu.true_user_id == u.id,
      where: pu.proxy_user_id == ^active_user.id and pu.active == true,
      limit: 1
    )
    |> Repo.one() || active_user
  end

  defp in_future?(nil, _now), do: false
  defp in_future?(%DateTime{} = dt, now), do: DateTime.compare(dt, now) == :gt

  defp iso_in_future?(iso, now) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> DateTime.compare(dt, now) == :gt
      _ -> false
    end
  end

  defp iso_in_future?(_, _now), do: false

  defp in_quiet_hours?(_hour, nil, _end_t), do: false
  defp in_quiet_hours?(_hour, _start_t, nil), do: false

  defp in_quiet_hours?(hour, %Time{hour: start_h}, %Time{hour: end_h}) do
    if start_h <= end_h do
      hour >= start_h and hour < end_h
    else
      hour >= start_h or hour < end_h
    end
  end

  defp parse_now(nil), do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp parse_now(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> DateTime.truncate(dt, :second)
      _ -> DateTime.utc_now() |> DateTime.truncate(:second)
    end
  end

  defp public_url(path) do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}#{path}"
  end
end
