defmodule Qlarius.Jobs.SendHourlyQaiAdAlertsWorker do
  @moduledoc """
  Sends well-behaved, zero-LLM-cost Sponster ad availability alerts over Qai
  Messages (iMessage / RCS / SMS).

  Guards:
    * Evaluates only each real user's currently active consumer persona (active
      proxy `MeFile` if proxying, else the real user's own `MeFile`)
    * Delivers via `true_user.mobile_number_encrypted`, with `[Proxy: @alias]`
      prefix when alerting on behalf of an active proxy
    * Only active `qai_messaging_connections` outside `paused_until` and `backoff_until`
    * Respects MeFile-scoped `qai_messages` / `ad_count` preference
    * Enforces a configurable daily proactive follow-up cap (default 180/line)
    * Applies automatic engagement backoff after 3 consecutive unanswered alerts
    * Logs outbound alerts into the MeFile's `"messages"` Qai session
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query
  require Logger

  alias Qlarius.DateTime, as: QlariusDateTime
  alias Qlarius.Notifications
  alias Qlarius.Qai.Message
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.{Connection, Tools}
  alias Qlarius.Qai.Sessions
  alias Qlarius.Repo

  @min_hours_between_alerts 6

  @impl Oban.Worker
  def perform(%Oban.Job{} = job) do
    now = parse_now(job.args["now"])
    remaining_budget = max(Messaging.daily_proactive_limit() - proactive_sent_today(now), 0)

    if remaining_budget == 0 do
      Logger.info("[QaiAdAlerts] Daily proactive follow-up cap reached, skipping")
      {:ok, %{sent: 0, skipped: 0, capped: true}}
    else
      targets = Notifications.list_deliverable_targets("qai_messages", "ad_count")

      {sent, skipped, failed} =
        Enum.reduce(targets, {0, 0, 0}, fn target, {s, sk, f} ->
          if s >= remaining_budget do
            {s, sk + 1, f}
          else
            case maybe_alert_target(target, now) do
              {:ok, :sent} -> {s + 1, sk, f}
              {:ok, _skip_reason} -> {s, sk + 1, f}
              {:error, _reason} -> {s, sk, f + 1}
            end
          end
        end)

      Logger.info("[QaiAdAlerts] Completed: sent=#{sent}, skipped=#{skipped}, failed=#{failed}")
      {:ok, %{sent: sent, skipped: skipped, failed: failed}}
    end
  end

  def eligible_for_hour?(
        %Connection{} = conn,
        true_user,
        active_user,
        pref,
        now \\ DateTime.utc_now()
      ) do
    tz = active_user.timezone || true_user.timezone || "America/New_York"
    user_local_hour = QlariusDateTime.current_hour_in_timezone(tz)

    Connection.active?(conn) and
      is_binary(true_user.mobile_number_encrypted) and
      true_user.mobile_number_encrypted != "" and
      not in_future?(conn.paused_until, now) and
      not in_future?(conn.backoff_until, now) and
      not is_nil(pref) and
      pref.enabled == true and
      user_local_hour in (pref.preferred_hours || []) and
      not in_quiet_hours?(user_local_hour, pref.quiet_hours_start, pref.quiet_hours_end) and
      not recently_alerted?(conn, now)
  end

  defp maybe_alert_target(
         %{
           true_user: true_user,
           active_user: active_user,
           me_file: me_file,
           preference: pref
         },
         now
       ) do
    case Messaging.active_connection_for_me_file(me_file.id) do
      %Connection{} = conn ->
        if eligible_for_hour?(conn, true_user, active_user, pref, now) do
          summary = Tools.sponster_summary(me_file)

          if summary.ad_count == 0 do
            {:ok, :no_ads}
          else
            send_alert(conn, true_user, active_user, me_file, summary, now)
          end
        else
          {:ok, :not_eligible}
        end

      nil ->
        {:ok, :not_connected}
    end
  end

  defp send_alert(conn, true_user, active_user, me_file, summary, now) do
    next_unanswered = (conn.consecutive_unanswered_alerts || 0) + 1
    backoff_until = compute_backoff(next_unanswered, now)

    clean_body = build_alert_text(active_user.alias, summary, next_unanswered)

    outbound_messages =
      Messaging.prepare_outbound_messages(clean_body, true_user, active_user)

    case Messaging.send_outbound_messages(true_user.mobile_number_encrypted, outbound_messages) do
      {:ok, meta} ->
        {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

        {:ok, msg} =
          Sessions.add_message(session, "assistant", clean_body,
            external_id: meta[:external_id],
            delivery_status: meta[:status],
            metadata: %{
              "kind" => "sponster_ad_alert",
              "ad_count" => summary.ad_count,
              "total_value" => summary.total_value
            }
          )

        {:ok, _} =
          Messaging.update_connection(conn, %{
            last_outbound_at: now,
            consecutive_unanswered_alerts: next_unanswered,
            backoff_until: backoff_until
          })

        Messaging.broadcast_session_updated(session.id, msg)
        {:ok, :sent}

      {:error, reason} ->
        Logger.error(
          "[QaiAdAlerts] Failed to send for me_file #{me_file.id} (true_user #{true_user.id}): #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  defp build_alert_text(
         user_alias,
         %{ad_count: count, total_value: total, ads_url: url},
         unanswered
       ) do
    plural = if count == 1, do: "ad", else: "ads"

    base =
      case rem(count + unanswered, 3) do
        0 ->
          "Hey #{user_alias} — you have #{count} Sponster #{plural} ready ($#{total} up for grabs): #{url}"

        1 ->
          "Quick heads up from Qai: #{count} live Sponster #{plural} waiting for your wallet ($#{total}): #{url}"

        _ ->
          "#{count} Sponster #{plural} ready for you ($#{total}). Tap whenever you've got a minute: #{url}"
      end

    if unanswered >= 3 do
      base <> "\n\nReply PAUSE anytime if you'd like me to text less often."
    else
      base
    end
  end

  defp compute_backoff(unanswered, now) when unanswered == 3 do
    DateTime.add(now, 3 * 86_400, :second)
  end

  defp compute_backoff(unanswered, now) when unanswered >= 4 do
    DateTime.add(now, 7 * 86_400, :second)
  end

  defp compute_backoff(_unanswered, _now), do: nil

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

  defp recently_alerted?(%Connection{last_outbound_at: nil}, _now), do: false

  defp recently_alerted?(%Connection{last_outbound_at: last_out}, now) do
    DateTime.diff(now, last_out, :second) < @min_hours_between_alerts * 3600
  end

  defp in_future?(nil, _now), do: false
  defp in_future?(%DateTime{} = dt, now), do: DateTime.compare(dt, now) == :gt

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
end
