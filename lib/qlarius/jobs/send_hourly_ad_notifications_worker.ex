defmodule Qlarius.Jobs.SendHourlyAdNotificationsWorker do
  use Oban.Worker, queue: :default, max_attempts: 3

  require Logger
  import Ecto.Query

  alias Qlarius.DateTime, as: QlariusDateTime
  alias Qlarius.Notifications
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.CampaignFilters
  alias Qlarius.Sponster.Offer
  alias Qlarius.Sponster.Offers

  @impl Oban.Worker
  def perform(_job) do
    current_utc_time = DateTime.utc_now()
    Logger.info("[AdNotifications] Starting hourly ad count notifications at #{current_utc_time}")

    targets = Notifications.list_deliverable_targets("web_push", "ad_count")

    targets_to_notify =
      Enum.filter(targets, fn %{
                                true_user: true_user,
                                active_user: active_user,
                                me_file: me_file,
                                preference: pref
                              } ->
        tz = active_user.timezone || true_user.timezone || "America/New_York"
        user_local_hour = QlariusDateTime.current_hour_in_timezone(tz)

        covered_by_qai_messages? =
          case Messaging.active_connection_for_me_file(me_file.id) do
            %Connection{} ->
              qai_pref = Notifications.get_preference(me_file.id, "qai_messages", "ad_count")
              qai_pref && qai_pref.enabled && user_local_hour in (qai_pref.preferred_hours || [])

            nil ->
              false
          end

        should_notify =
          pref && pref.enabled && user_local_hour in (pref.preferred_hours || []) &&
            not Notifications.in_quiet_hours?(user_local_hour, pref) &&
            not covered_by_qai_messages?

        if should_notify do
          Logger.debug(
            "[AdNotifications] MeFile #{me_file.id} (true_user #{true_user.id}) matches: local_hour=#{user_local_hour}, tz=#{tz}"
          )
        end

        should_notify
      end)

    Logger.info("[AdNotifications] Found #{length(targets_to_notify)} targets to notify")

    results =
      Enum.map(targets_to_notify, fn target ->
        case send_notification_for_target(target) do
          {:ok, :sent} ->
            Logger.info(
              "[AdNotifications] Sent notification for me_file #{target.me_file.id} to user #{target.true_user.id}"
            )

            {:ok, :sent}

          {:ok, :no_ads} ->
            Logger.debug("[AdNotifications] MeFile #{target.me_file.id} has no ads, skipping")
            {:ok, :skipped}

          {:ok, :no_subscriptions} ->
            Logger.debug(
              "[AdNotifications] True user #{target.true_user.id} has no active subscriptions"
            )

            {:ok, :skipped}

          {:error, reason} ->
            Logger.error(
              "[AdNotifications] Failed to send for me_file #{target.me_file.id}: #{inspect(reason)}"
            )

            {:error, reason}
        end
      end)

    successful = Enum.count(results, fn result -> match?({:ok, :sent}, result) end)
    skipped = Enum.count(results, fn result -> match?({:ok, _}, result) end) - successful
    failed = Enum.count(results, fn result -> match?({:error, _}, result) end)

    Logger.info(
      "[AdNotifications] Completed: #{successful} sent, #{skipped} skipped, #{failed} failed"
    )

    {:ok, %{successful: successful, skipped: skipped, failed: failed}}
  end

  defp send_notification_for_target(%{
         true_user: true_user,
         active_user: active_user,
         me_file: me_file,
         is_proxy?: is_proxy?
       }) do
    active_offers = get_active_offers(me_file.id)
    ad_count = length(active_offers)

    if ad_count == 0 do
      {:ok, :no_ads}
    else
      total_value = Offers.total_active_offer_amount(me_file) || Decimal.new(0)
      total_value_float = Decimal.to_float(total_value)
      opts = if is_proxy?, do: [proxy_alias: active_user.alias], else: []

      Notifications.send_ad_count_notification(
        true_user,
        me_file,
        ad_count,
        total_value_float,
        opts
      )
    end
  end

  defp get_active_offers(me_file_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file_id and o.is_current == true,
      order_by: [desc: o.offer_amt]
    )
    |> CampaignFilters.live_now(now)
    |> Repo.all()
  end
end
