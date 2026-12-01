defmodule Qlarius.Notifications do
  @moduledoc """
  Internal notification system with full data sovereignty.
  Manages transport endpoints on `User` (`true_user`), consumer preferences on
  `MeFile`, proxy-aware target resolution, delivery, and tracking.
  """

  import Ecto.Query
  require Logger

  alias Qlarius.Accounts.UserProxy
  alias Qlarius.Notifications.{Log, Preference, PushSubscription}
  alias Qlarius.Repo
  alias Qlarius.System

  @default_preferred_hours [9, 18]
  @default_cta "Tap to access and sell your attention now."

  ## Device Push Subscriptions (bound to `true_user`)

  def subscribe_to_push(user_id, subscription_data, device_info \\ %{}) do
    %PushSubscription{}
    |> PushSubscription.changeset(%{
      user_id: user_id,
      subscription_data: subscription_data,
      device_type: device_info[:type],
      user_agent: device_info[:user_agent],
      last_used_at: DateTime.utc_now()
    })
    |> Repo.insert()
  end

  def unsubscribe_from_push(subscription_id) do
    case Repo.get(PushSubscription, subscription_id) do
      nil ->
        {:error, :not_found}

      sub ->
        sub
        |> PushSubscription.changeset(%{active: false})
        |> Repo.update()
    end
  end

  def unsubscribe_by_endpoint(user_id, endpoint) do
    Logger.info(
      "Attempting to unsubscribe user_id=#{user_id}, endpoint=#{String.slice(endpoint, 0..50)}..."
    )

    query =
      from(s in PushSubscription,
        where:
          s.user_id == ^user_id and
            s.active == true and
            fragment("?->>'endpoint' = ?", s.subscription_data, ^endpoint)
      )

    case Repo.one(query) do
      nil ->
        Logger.warning("No active subscription found for endpoint")
        {:error, :not_found}

      sub ->
        Logger.info("Found subscription id=#{sub.id}, marking as inactive")

        result =
          sub
          |> PushSubscription.changeset(%{active: false})
          |> Repo.update()

        Logger.info("Unsubscribe result: #{inspect(result)}")
        result
    end
  end

  def get_active_subscriptions(user_id) do
    from(s in PushSubscription,
      where: s.user_id == ^user_id and s.active == true
    )
    |> Repo.all()
  end

  ## Consumer Notification Preferences (scoped to `me_file_id`)

  def get_preferences(me_file_id) when is_integer(me_file_id) do
    from(p in Preference, where: p.me_file_id == ^me_file_id)
    |> Repo.all()
  end

  def get_preferences(_), do: []

  def get_preference(me_file_id, channel, category) when is_integer(me_file_id) do
    Repo.get_by(Preference, me_file_id: me_file_id, channel: channel, category: category)
  end

  def get_preference(_, _channel, _category), do: nil

  def update_preference(me_file_id, channel, category, attrs) when is_integer(me_file_id) do
    case get_preference(me_file_id, channel, category) do
      nil ->
        %Preference{}
        |> Preference.changeset(
          Map.merge(attrs, %{
            me_file_id: me_file_id,
            channel: channel,
            category: category
          })
        )
        |> Repo.insert()

      pref ->
        pref
        |> Preference.changeset(attrs)
        |> Repo.update()
    end
  end

  def ensure_default_preferences(me_file_id) when is_integer(me_file_id) do
    case get_preference(me_file_id, "web_push", "ad_count") do
      nil ->
        update_preference(me_file_id, "web_push", "ad_count", %{
          enabled: true,
          preferred_hours: @default_preferred_hours,
          quiet_hours_start: ~T[22:00:00],
          quiet_hours_end: ~T[07:00:00]
        })

      _existing ->
        {:ok, :already_exists}
    end
  end

  def ensure_default_preferences(_), do: {:ok, :skipped}

  @doc """
  Returns deliverable consumer targets for an enabled `(channel, category)`
  preference, respecting active proxy precedence:

    * If a real `true_user` currently has an active `UserProxy`, ONLY the active
      proxy's `MeFile` is returned (with `true_user` as the transport owner and
      `is_proxy?: true`); the `true_user`'s own `MeFile` and inactive proxy
      `MeFile`s are excluded.
    * Otherwise, the real user's own `MeFile` is returned (`is_proxy?: false`).
  """
  def list_deliverable_targets(channel, category) do
    prefs =
      from(p in Preference,
        where: p.channel == ^channel and p.category == ^category and p.enabled == true,
        preload: [me_file: :user]
      )
      |> Repo.all()

    if prefs == [] do
      []
    else
      owner_user_ids =
        prefs
        |> Enum.map(fn p -> p.me_file && p.me_file.user_id end)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      proxy_rows_by_proxy_id =
        from(up in UserProxy,
          where: up.proxy_user_id in ^owner_user_ids,
          preload: [:true_user]
        )
        |> Repo.all()
        |> Map.new(fn up -> {up.proxy_user_id, up} end)

      true_users_with_active_proxy =
        from(up in UserProxy,
          where: up.true_user_id in ^owner_user_ids and up.active == true,
          select: up.true_user_id
        )
        |> Repo.all()
        |> MapSet.new()

      Enum.reduce(prefs, [], fn pref, acc ->
        me_file = pref.me_file
        owner_user = me_file && me_file.user

        cond do
          is_nil(me_file) or is_nil(owner_user) ->
            acc

          Map.has_key?(proxy_rows_by_proxy_id, owner_user.id) ->
            proxy_row = Map.fetch!(proxy_rows_by_proxy_id, owner_user.id)

            if proxy_row.active and not is_nil(proxy_row.true_user) do
              [
                %{
                  true_user: proxy_row.true_user,
                  active_user: owner_user,
                  me_file: me_file,
                  preference: pref,
                  is_proxy?: true
                }
                | acc
              ]
            else
              acc
            end

          MapSet.member?(true_users_with_active_proxy, owner_user.id) ->
            acc

          true ->
            [
              %{
                true_user: owner_user,
                active_user: owner_user,
                me_file: me_file,
                preference: pref,
                is_proxy?: false
              }
              | acc
            ]
        end
      end)
      |> Enum.reverse()
    end
  end

  def should_send_now?(me_file_id, hour) do
    pref = get_preference(me_file_id, "web_push", "ad_count")

    cond do
      is_nil(pref) -> false
      !pref.enabled -> false
      in_quiet_hours?(hour, pref) -> false
      hour not in (pref.preferred_hours || []) -> false
      true -> true
    end
  end

  def in_quiet_hours?(hour, pref) do
    case {pref.quiet_hours_start, pref.quiet_hours_end} do
      {nil, nil} ->
        false

      {start_time, end_time} ->
        current_time = Time.new!(hour, 0, 0)

        if Time.compare(start_time, end_time) == :gt do
          Time.compare(current_time, start_time) != :lt or
            Time.compare(current_time, end_time) != :gt
        else
          Time.compare(current_time, start_time) != :lt and
            Time.compare(current_time, end_time) != :gt
        end
    end
  end

  ## Delivery & Logging

  def send_ad_count_notification(true_user, me_file, ad_count, total_value, opts \\ []) do
    subscriptions = get_active_subscriptions(true_user.id)

    Logger.info(
      "Sending ad count notification to user #{true_user.id} (me_file #{me_file.id}), found #{length(subscriptions)} subscriptions"
    )

    if Enum.empty?(subscriptions) do
      {:ok, :no_subscriptions}
    else
      notification = build_ad_count_notification(ad_count, total_value, opts)
      Logger.debug("Built notification: #{inspect(notification)}")

      results =
        Enum.map(subscriptions, fn sub ->
          result = send_web_push(sub, notification)
          Logger.debug("Web push result: #{inspect(result)}")
          result
        end)

      log_notification(true_user.id, me_file.id, :ad_count, "web_push", notification)

      if Enum.any?(results, &match?({:ok, _}, &1)) do
        {:ok, :sent}
      else
        Logger.error("All web push sends failed: #{inspect(results)}")
        {:error, :all_failed}
      end
    end
  end

  def build_ad_count_notification(ad_count, total_value, opts \\ []) do
    formatted_value = :erlang.float_to_binary(total_value, decimals: 2)
    cta = get_random_cta()

    title =
      case Keyword.get(opts, :proxy_alias) do
        alias_name when is_binary(alias_name) and alias_name != "" ->
          "Sponster (@#{alias_name})"

        _ ->
          "Sponster"
      end

    %{
      title: title,
      body: "You have #{ad_count} sponsor ads totaling $#{formatted_value}. #{cta}",
      icon: "/images/qadabra_app_icon_192.png",
      badge: "/images/qadabra_app_icon_192.png",
      data: %{
        url: "/ads",
        unread_count: ad_count
      }
    }
  end

  defp get_random_cta do
    case System.get_global_variable("PUSH_NOTIFICATION_SPONSTER_ADS_CTAS") do
      nil ->
        @default_cta

      ctas_string when is_binary(ctas_string) ->
        ctas_string
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))
        |> case do
          [] -> @default_cta
          ctas -> Enum.random(ctas)
        end

      _ ->
        @default_cta
    end
  end

  defp send_web_push(subscription, notification) do
    Logger.info("Sending web push notification")

    subscription_with_atom_keys = %{
      endpoint: subscription.subscription_data["endpoint"],
      keys: %{
        auth: subscription.subscription_data["keys"]["auth"],
        p256dh: subscription.subscription_data["keys"]["p256dh"]
      }
    }

    payload = Jason.encode!(notification)

    case WebPushEncryption.send_web_push(payload, subscription_with_atom_keys) do
      {:ok, %{status_code: status}} when status in 200..299 ->
        Logger.info("Web push delivered successfully: #{status}")
        update_subscription_last_used(subscription)
        {:ok, :delivered}

      {:ok, %{status_code: 410} = resp} ->
        Logger.warning("Subscription expired (410): #{inspect(resp)}")
        mark_subscription_inactive(subscription)
        {:error, :subscription_expired}

      {:ok, %{status_code: status} = resp} ->
        Logger.error("Web push failed with status #{status}: #{inspect(resp)}")
        {:error, {:http_error, status}}

      {:error, reason} ->
        Logger.error("Failed to send web push: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp update_subscription_last_used(subscription) do
    subscription
    |> PushSubscription.changeset(%{last_used_at: DateTime.utc_now()})
    |> Repo.update()
  end

  defp mark_subscription_inactive(subscription) do
    subscription
    |> PushSubscription.changeset(%{active: false})
    |> Repo.update()
  end

  defp log_notification(user_id, me_file_id, type, channel, notification) do
    %Log{}
    |> Log.changeset(%{
      user_id: user_id,
      me_file_id: me_file_id,
      notification_type: to_string(type),
      channel: channel,
      title: notification.title,
      body: notification.body,
      data: notification.data,
      sent_at: DateTime.utc_now()
    })
    |> Repo.insert()
  end

  def mark_delivered(log_id) do
    case Repo.get(Log, log_id) do
      nil ->
        {:error, :not_found}

      log ->
        log
        |> Ecto.Changeset.change(%{delivered_at: DateTime.utc_now()})
        |> Repo.update()
    end
  end

  def mark_clicked(log_id) do
    case Repo.get(Log, log_id) do
      nil ->
        {:error, :not_found}

      log ->
        log
        |> Ecto.Changeset.change(%{clicked_at: DateTime.utc_now()})
        |> Repo.update()
    end
  end

  def get_notification_stats(user_id, days_back \\ 30) do
    since = DateTime.utc_now() |> DateTime.add(-days_back * 24 * 60 * 60, :second)

    from(l in Log,
      where: l.user_id == ^user_id and l.sent_at > ^since,
      select: %{
        total_sent: count(l.id),
        delivered: fragment("COUNT(?) FILTER (WHERE ? IS NOT NULL)", l.id, l.delivered_at),
        clicked: fragment("COUNT(?) FILTER (WHERE ? IS NOT NULL)", l.id, l.clicked_at),
        failed: fragment("COUNT(?) FILTER (WHERE ? IS NOT NULL)", l.id, l.failed_at)
      }
    )
    |> Repo.one()
  end
end
