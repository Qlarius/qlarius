defmodule QlariusWeb.UserSettingsLive do
  use QlariusWeb, :live_view

  import QlariusWeb.PWAHelpers
  import QlariusWeb.Components.CustomComponentsMobile, only: [toggle: 1, local_toggle: 1]
  alias Qlarius.Notifications
  alias Qlarius.Accounts
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Qai.Sessions
  alias Qlarius.Timezones
  alias Qlarius.YouData.MeFiles

  on_mount {QlariusWeb.DetectMobile, :detect_mobile}

  def render(assigns) do
    ~H"""
    <div id="settings-pwa-detect" phx-hook="HiPagePWADetect">
      <Layouts.mobile
        {assigns}
        title="Settings"
        slide_over_active={@selected_setting != nil}
        slide_over_title={get_setting_title(@selected_setting)}
      >
        <:slide_over_content>
          {render_setting_content(assigns)}
        </:slide_over_content>

        <%!-- Main content: Settings list --%>
        <div class="mx-auto max-w-2xl flex flex-col gap-6">
          <div>
            <h2 class={settings_section_heading_classes()}>General</h2>
            <.surface_panel padding={false}>
              <ul class={settings_list_classes()}>
                <li
                  class={settings_list_row_classes()}
                  phx-click="open_setting"
                  phx-value-setting="notifications"
                >
                  <div class="flex items-center mr-3">
                    <.icon name="hero-bell" class="h-6 w-6 text-base-content/70" />
                  </div>
                  <div class="list-col-grow">
                    <div class="text-xl font-medium text-base-content">Notifications</div>
                  </div>
                  <div class="flex items-center">
                    <.icon name="hero-chevron-right" class="h-5 w-5 text-base-content/40" />
                  </div>
                </li>

                <li
                  class={settings_list_row_classes()}
                  phx-click="open_setting"
                  phx-value-setting="time_zone"
                >
                  <div class="flex items-center mr-3">
                    <.icon name="hero-globe-alt" class="h-6 w-6 text-base-content/70" />
                  </div>
                  <div class="list-col-grow">
                    <div class="text-xl font-medium text-base-content">Time Zone</div>
                  </div>
                  <div class="flex items-center">
                    <.icon name="hero-chevron-right" class="h-5 w-5 text-base-content/40" />
                  </div>
                </li>

                <li
                  class={settings_list_row_classes()}
                  phx-click="open_setting"
                  phx-value-setting="audio_alerts"
                >
                  <div class="flex items-center mr-3">
                    <.icon name="hero-speaker-wave" class="h-6 w-6 text-base-content/70" />
                  </div>
                  <div class="list-col-grow">
                    <div class="text-xl font-medium text-base-content">Audio Alerts</div>
                  </div>
                  <div class="flex items-center">
                    <.icon name="hero-chevron-right" class="h-5 w-5 text-base-content/40" />
                  </div>
                </li>

                <li
                  class={settings_list_row_classes()}
                  phx-click="open_setting"
                  phx-value-setting="tiqit_privacy"
                >
                  <div class="flex items-center mr-3">
                    <.icon name="hero-shield-check" class="h-6 w-6 text-base-content/70" />
                  </div>
                  <div class="list-col-grow">
                    <div class="text-xl font-medium text-base-content">Tiqit Privacy</div>
                  </div>
                  <div class="flex items-center">
                    <.icon name="hero-chevron-right" class="h-5 w-5 text-base-content/40" />
                  </div>
                </li>
              </ul>
            </.surface_panel>
          </div>

          <div>
            <h2 class={settings_section_heading_classes()}>Qai</h2>
            <.surface_panel padding={false}>
              <ul class={settings_list_classes()}>
                <li
                  class={settings_list_row_classes()}
                  phx-click="open_setting"
                  phx-value-setting="qai"
                >
                  <div class="flex items-center mr-3">
                    <.icon name="hero-sparkles" class="h-6 w-6 text-base-content/70" />
                  </div>
                  <div class="list-col-grow">
                    <div class="text-xl font-medium text-base-content">Qai &amp; Messages</div>
                  </div>
                  <div class="flex items-center">
                    <.icon name="hero-chevron-right" class="h-5 w-5 text-base-content/40" />
                  </div>
                </li>
              </ul>
            </.surface_panel>
          </div>

          <div>
            <h2 class={settings_section_heading_classes()}>YouData</h2>
            <.surface_panel padding={false}>
              <ul class={settings_list_classes()}>
                <li
                  class={settings_list_row_classes()}
                  phx-click="open_setting"
                  phx-value-setting="ai_connectors"
                >
                  <div class="flex items-center mr-3">
                    <.icon name="hero-cpu-chip" class="h-6 w-6 text-base-content/70" />
                  </div>
                  <div class="list-col-grow">
                    <div class="text-xl font-medium text-base-content">AI Connectors</div>
                  </div>
                  <div class="flex items-center">
                    <.icon name="hero-chevron-right" class="h-5 w-5 text-base-content/40" />
                  </div>
                </li>
                <li
                  class={settings_list_row_classes()}
                  phx-click="open_setting"
                  phx-value-setting="me_file_tag_export"
                >
                  <div class="flex items-center mr-3">
                    <.icon name="hero-arrow-down-tray" class="h-6 w-6 text-base-content/70" />
                  </div>
                  <div class="list-col-grow">
                    <div class="text-xl font-medium text-base-content">MeFile Tag Export</div>
                  </div>
                  <div class="flex items-center">
                    <.icon name="hero-chevron-right" class="h-5 w-5 text-base-content/40" />
                  </div>
                </li>
              </ul>
            </.surface_panel>
          </div>

          <%= if @current_scope.true_user.role == "admin" do %>
            <div>
              <h2 class={settings_section_heading_classes()}>Admin</h2>
              <.surface_panel padding={false}>
                <ul class={settings_list_classes()}>
                  <li
                    class={settings_list_row_classes()}
                    phx-click="open_setting"
                    phx-value-setting="proxy_users"
                  >
                    <div class="flex items-center mr-3">
                      <.icon name="hero-user-group" class="h-6 w-6 text-base-content/70" />
                    </div>
                    <div class="list-col-grow">
                      <div class="text-xl font-medium text-base-content">Proxy Users</div>
                    </div>
                    <div class="flex items-center">
                      <.icon name="hero-chevron-right" class="h-5 w-5 text-base-content/40" />
                    </div>
                  </li>
                </ul>
              </.surface_panel>
            </div>
          <% end %>
        </div>
      </Layouts.mobile>
    </div>
    """
  end

  def mount(params, session, socket) do
    me_file = socket.assigns.current_scope.user.me_file
    true_user_id = socket.assigns.current_scope.true_user.id
    Notifications.ensure_default_preferences(me_file.id)

    socket =
      socket
      |> assign(:title, "Settings")
      |> assign(:current_path, "/settings")
      |> assign(:selected_setting, nil)
      |> init_pwa_assigns(session)
      |> assign(:notification_preference, nil)
      |> assign(:current_device_subscribed, false)
      |> assign(:device_subscription_supported, true)
      |> assign(:total_devices_subscribed, 0)

    # Auto-open a setting panel if specified in query params
    socket =
      case Map.get(params, "setting") do
        "notifications" ->
          preference = Notifications.get_preference(me_file.id, "web_push", "ad_count")
          subscriptions = Notifications.get_active_subscriptions(true_user_id)

          socket
          |> assign(:selected_setting, "notifications")
          |> assign(:notification_preference, preference)
          |> assign(:total_devices_subscribed, length(subscriptions))

        "time_zone" ->
          timezone = socket.assigns.current_scope.user.timezone || Timezones.default()
          current_time = Qlarius.DateTime.current_time_in_timezone(timezone)

          socket
          |> assign(:selected_setting, "time_zone")
          |> assign(:current_timezone, timezone)
          |> assign(:current_time, current_time)

        "ai_connectors" ->
          assign(socket, :selected_setting, "ai_connectors")

        "me_file_tag_export" ->
          assign(socket, :selected_setting, "me_file_tag_export")

        "qai" ->
          load_qai_setting_assigns(socket)

        _ ->
          socket
      end

    {:ok, socket}
  end

  def handle_event("pwa_detected", params, socket) do
    handle_pwa_detection(socket, params)
  end

  def handle_event("referral_code_from_storage", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("open_setting", %{"setting" => "proxy_users"}, socket) do
    # Navigate to separate LiveView for proxy users (complex functionality)
    {:noreply, push_navigate(socket, to: ~p"/proxy_users")}
  end

  def handle_event("open_setting", %{"setting" => "notifications"}, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id
    true_user_id = socket.assigns.current_scope.true_user.id
    preference = Notifications.get_preference(me_file_id, "web_push", "ad_count")
    subscriptions = Notifications.get_active_subscriptions(true_user_id)

    {:noreply,
     socket
     |> assign(:selected_setting, "notifications")
     |> assign(:notification_preference, preference)
     |> assign(:total_devices_subscribed, length(subscriptions))}
  end

  def handle_event("open_setting", %{"setting" => "time_zone"}, socket) do
    timezone = socket.assigns.current_scope.user.timezone || Timezones.default()
    current_time = Qlarius.DateTime.current_time_in_timezone(timezone)

    {:noreply,
     socket
     |> assign(:selected_setting, "time_zone")
     |> assign(:current_timezone, timezone)
     |> assign(:current_time, current_time)}
  end

  def handle_event("open_setting", %{"setting" => "audio_alerts"}, socket) do
    {:noreply, assign(socket, :selected_setting, "audio_alerts")}
  end

  def handle_event("open_setting", %{"setting" => "tiqit_privacy"}, socket) do
    fleet_after_hours = socket.assigns.current_scope.user.fleet_after_hours || 24

    {:noreply,
     socket
     |> assign(:selected_setting, "tiqit_privacy")
     |> assign(:fleet_after_hours, fleet_after_hours)}
  end

  def handle_event("open_setting", %{"setting" => "qai"}, socket) do
    {:noreply, load_qai_setting_assigns(socket)}
  end

  def handle_event("open_setting", %{"setting" => setting}, socket) do
    {:noreply, assign(socket, :selected_setting, setting)}
  end

  def handle_event("close_slide_over", _params, socket) do
    {:noreply,
     socket
     |> assign(:selected_setting, nil)
     |> assign(:notification_preference, nil)}
  end

  def handle_event("toggle_enabled", _params, socket) do
    currently_subscribed = socket.assigns.current_device_subscribed

    if !currently_subscribed do
      # Toggling ON - request subscription
      {:noreply, push_event(socket, "request-push-permission", %{})}
    else
      # Toggling OFF - request unsubscription
      {:noreply, push_event(socket, "request-push-unsubscribe", %{})}
    end
  end

  def handle_event("device_subscribed", _params, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id
    true_user_id = socket.assigns.current_scope.true_user.id
    subscriptions = Notifications.get_active_subscriptions(true_user_id)

    # Also enable this MeFile's notification preferences when device subscribes
    {:ok, updated_pref} =
      Notifications.update_preference(me_file_id, "web_push", "ad_count", %{enabled: true})

    {:noreply,
     socket
     |> assign(:current_device_subscribed, true)
     |> assign(:notification_preference, updated_pref)
     |> assign(:total_devices_subscribed, length(subscriptions))
     |> put_flash(:info, "This device is subscribed to push notifications")}
  end

  def handle_event("device_not_subscribed", %{"supported" => false}, socket) do
    true_user_id = socket.assigns.current_scope.true_user.id
    subscriptions = Notifications.get_active_subscriptions(true_user_id)

    {:noreply,
     socket
     |> assign(:current_device_subscribed, false)
     |> assign(:device_subscription_supported, false)
     |> assign(:total_devices_subscribed, length(subscriptions))}
  end

  def handle_event("device_not_subscribed", _params, socket) do
    true_user_id = socket.assigns.current_scope.true_user.id
    subscriptions = Notifications.get_active_subscriptions(true_user_id)

    {:noreply,
     socket
     |> assign(:current_device_subscribed, false)
     |> assign(:total_devices_subscribed, length(subscriptions))}
  end

  def handle_event("permission_granted", _params, socket) do
    # Don't mark as subscribed yet - wait for actual device_subscribed event
    # after the subscription is successfully saved to server
    {:noreply, socket}
  end

  def handle_event("permission_denied", _params, socket) do
    {:noreply,
     socket
     |> assign(:current_device_subscribed, false)
     |> put_flash(
       :error,
       "❌ Push notifications were denied. Please enable them in your browser settings."
     )}
  end

  def handle_event("device_unsubscribed", %{"endpoint" => endpoint}, socket) do
    require Logger

    Logger.info(
      "🔔 device_unsubscribed event received with endpoint: #{String.slice(endpoint, 0..50)}..."
    )

    true_user_id = socket.assigns.current_scope.true_user.id

    case Notifications.unsubscribe_by_endpoint(true_user_id, endpoint) do
      {:ok, _} ->
        subscriptions = Notifications.get_active_subscriptions(true_user_id)
        Logger.info("✅ Successfully unsubscribed. Active subscriptions: #{length(subscriptions)}")

        {:noreply,
         socket
         |> assign(:current_device_subscribed, false)
         |> assign(:total_devices_subscribed, length(subscriptions))
         |> put_flash(:info, "This device has been unsubscribed from push notifications")}

      {:error, reason} ->
        Logger.error("❌ Failed to unsubscribe: #{inspect(reason)}")
        {:noreply, put_flash(socket, :error, "Failed to unsubscribe device")}
    end
  end

  def handle_event("unsubscribe_failed", %{"error" => error}, socket) do
    {:noreply, put_flash(socket, :error, "❌ Failed to unsubscribe: #{error}")}
  end

  def handle_event("subscription_failed", %{"error" => error}, socket) do
    {:noreply,
     socket
     |> assign(:current_device_subscribed, false)
     |> put_flash(:error, "❌ Failed to subscribe: #{error}")}
  end

  def handle_event("toggle_hour", %{"hour" => hour_str}, socket) do
    hour = String.to_integer(hour_str)
    me_file_id = socket.assigns.current_scope.user.me_file.id
    current_hours = socket.assigns.notification_preference.preferred_hours

    new_hours =
      if hour in current_hours do
        List.delete(current_hours, hour)
      else
        [hour | current_hours] |> Enum.sort()
      end

    {:ok, updated_pref} =
      Notifications.update_preference(
        me_file_id,
        "web_push",
        "ad_count",
        %{preferred_hours: new_hours}
      )

    {:noreply, assign(socket, :notification_preference, updated_pref)}
  end

  def handle_event("preset", %{"preset" => preset}, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id

    new_hours =
      case preset do
        "morning" -> [6, 7, 8, 9, 10]
        "evening" -> [20, 21, 22, 23]
        "worker" -> [9, 12, 18]
        "clear" -> []
      end

    {:ok, updated_pref} =
      Notifications.update_preference(
        me_file_id,
        "web_push",
        "ad_count",
        %{preferred_hours: new_hours}
      )

    {:noreply, assign(socket, :notification_preference, updated_pref)}
  end

  def handle_event("update_quiet_start", %{"hour" => hour_str}, socket) do
    hour = String.to_integer(hour_str)
    me_file_id = socket.assigns.current_scope.user.me_file.id

    {:ok, updated_pref} =
      Notifications.update_preference(
        me_file_id,
        "web_push",
        "ad_count",
        %{quiet_hours_start: Time.new!(hour, 0, 0)}
      )

    {:noreply, assign(socket, :notification_preference, updated_pref)}
  end

  def handle_event("update_quiet_end", %{"hour" => hour_str}, socket) do
    hour = String.to_integer(hour_str)
    me_file_id = socket.assigns.current_scope.user.me_file.id

    {:ok, updated_pref} =
      Notifications.update_preference(
        me_file_id,
        "web_push",
        "ad_count",
        %{quiet_hours_end: Time.new!(hour, 0, 0)}
      )

    {:noreply, assign(socket, :notification_preference, updated_pref)}
  end

  def handle_event("update_timezone", %{"timezone" => timezone}, socket) do
    require Logger
    Logger.info("🕐 Timezone update requested: #{timezone}")

    user = socket.assigns.current_scope.user

    case Accounts.update_user(user, %{timezone: timezone}) do
      {:ok, updated_user} ->
        current_time = Qlarius.DateTime.current_time_in_timezone(timezone)
        Logger.info("✅ Timezone updated to #{timezone}, current time: #{current_time}")

        {:noreply,
         socket
         |> put_flash(:info, "Time zone updated successfully")
         |> assign(:current_scope, %{socket.assigns.current_scope | user: updated_user})
         |> assign(:current_timezone, timezone)
         |> assign(:current_time, current_time)}

      {:error, changeset} ->
        Logger.error("❌ Failed to update timezone: #{inspect(changeset)}")

        {:noreply,
         socket
         |> put_flash(:error, "Failed to update time zone")}
    end
  end

  def handle_event("update_fleet_after_hours", %{"fleet_after_hours" => hours_str}, socket) do
    hours = String.to_integer(hours_str)
    user = socket.assigns.current_scope.user

    case Accounts.update_user(user, %{fleet_after_hours: hours}) do
      {:ok, updated_user} ->
        {:noreply,
         socket
         |> assign(:fleet_after_hours, hours)
         |> assign(:current_scope, %{socket.assigns.current_scope | user: updated_user})
         |> put_flash(:info, "AutoFleet timing updated")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Failed to update AutoFleet timing")}
    end
  end

  def handle_event(
        "update_qai_chat_fleet_after_hours",
        %{"qai_chat_fleet_after_hours" => hours_str},
        socket
      ) do
    hours = String.to_integer(hours_str)
    user = socket.assigns.current_scope.user

    case MeFiles.update_qai_preferences(user.me_file, %{qai_chat_fleet_after_hours: hours}) do
      {:ok, updated_me_file} ->
        updated_user = %{user | me_file: updated_me_file}

        {:noreply,
         socket
         |> assign(:qai_chat_fleet_after_hours, hours)
         |> assign(:current_scope, %{socket.assigns.current_scope | user: updated_user})
         |> put_flash(:info, "In-app Qai chat fleeting timing updated")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Failed to update Qai chat fleeting timing")}
    end
  end

  def handle_event(
        "update_qai_messages_fleet_after_days",
        %{"qai_messages_fleet_after_days" => days_str},
        socket
      ) do
    days = String.to_integer(days_str)
    user = socket.assigns.current_scope.user

    case MeFiles.update_qai_preferences(user.me_file, %{qai_messages_fleet_after_days: days}) do
      {:ok, updated_me_file} ->
        updated_user = %{user | me_file: updated_me_file}

        {:noreply,
         socket
         |> assign(:qai_messages_fleet_after_days, days)
         |> assign(:current_scope, %{socket.assigns.current_scope | user: updated_user})
         |> put_flash(:info, "Qai Messages fleeting timing updated")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Failed to update Qai Messages fleeting timing")}
    end
  end

  def handle_event("toggle_qai_messaging_pause", _params, socket) do
    case socket.assigns[:qai_connection] do
      %Connection{status: "active"} = conn ->
        {:ok, updated} = Messaging.pause_connection(conn)

        {:noreply,
         socket
         |> assign(:qai_connection, updated)
         |> put_flash(:info, "Qai Messages alerts paused")}

      %Connection{} = conn ->
        {:ok, updated} = Messaging.resume_connection(conn)

        {:noreply,
         socket
         |> assign(:qai_connection, updated)
         |> put_flash(:info, "Qai Messages alerts resumed")}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("clear_qai_messages_history", _params, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id
    _ = Sessions.clear_messages_session(me_file_id)

    {:noreply, put_flash(socket, :info, "Qai Messages server history cleared")}
  end

  def handle_event("toggle_qai_ad_alerts", _params, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id
    current = socket.assigns[:qai_ad_preference]
    new_enabled = not (current && current.enabled)

    {:ok, updated_pref} =
      Notifications.update_preference(me_file_id, "qai_messages", "ad_count", %{
        enabled: new_enabled,
        preferred_hours: (current && current.preferred_hours) || [9, 18],
        quiet_hours_start: (current && current.quiet_hours_start) || ~T[22:00:00],
        quiet_hours_end: (current && current.quiet_hours_end) || ~T[07:00:00]
      })

    {:noreply,
     socket
     |> assign(:qai_ad_preference, updated_pref)
     |> put_flash(
       :info,
       if(new_enabled, do: "Qai Sponster ad texts enabled", else: "Qai Sponster ad texts muted")
     )}
  end

  def handle_event("timezone_detected", %{"timezone" => detected_tz}, socket) do
    user = socket.assigns.current_scope.user

    # Only fill a zone the user has never stored. An explicit choice, including
    # Eastern, must stick; nil is the unset value (see users.timezone).
    with nil <- user.timezone,
         timezone when is_binary(timezone) <- Timezones.detect_from_browser(detected_tz),
         {:ok, updated_user} <- Accounts.update_user(user, %{timezone: timezone}) do
      {:noreply,
       socket
       |> assign(:current_scope, %{socket.assigns.current_scope | user: updated_user})
       |> assign(:current_timezone, timezone)
       |> assign(:current_time, Qlarius.DateTime.current_time_in_timezone(timezone))}
    else
      _ -> {:noreply, socket}
    end
  end

  defp get_setting_title("notifications"), do: "Notifications"
  defp get_setting_title("time_zone"), do: "Time Zone"
  defp get_setting_title("audio_alerts"), do: "Audio Alerts"
  defp get_setting_title("tiqit_privacy"), do: "Tiqit Privacy"
  defp get_setting_title("qai"), do: "Qai & Messages"
  defp get_setting_title("ai_connectors"), do: "AI Connectors"
  defp get_setting_title("me_file_tag_export"), do: "MeFile Tag Export"
  defp get_setting_title("proxy_users"), do: "Manage Proxy Users"
  defp get_setting_title(_), do: "Settings"

  defp render_setting_content(
         %{selected_setting: "notifications", notification_preference: pref} = assigns
       )
       when not is_nil(pref) do
    ~H"""
    <div
      class="pb-8 w-full max-w-2xl mx-auto flex flex-col gap-4"
      id="push-notifications-container"
      phx-hook="PushNotifications"
    >
      <.surface_panel>
        <h2 class={settings_panel_title_classes()}>
          <.icon name="hero-megaphone" class="w-5 h-5" /> Push Notifications
        </h2>

        <div class="form-control">
          <div class="flex items-start justify-start gap-5 my-3">
            <span class="text-lg font-semibold text-base-content/70">OFF</span>
            <.toggle
              id="push-notification-toggle"
              checked={@current_device_subscribed}
              click="toggle_enabled"
              disabled={!@device_subscription_supported}
            />
            <span class="text-lg font-semibold text-base-content/70">ON</span>
          </div>

          <%!-- Device Status Messages --%>
          <div class="mt-5 space-y-1">
            <p :if={!@device_subscription_supported} class="text-sm text-error">
              Push notifications not supported on this browser/device
            </p>

            <p
              :if={@device_subscription_supported and @current_device_subscribed}
              class="text-sm text-success"
            >
              This device is subscribed to notifications. Adjust your preferences below to customize your notifications.
            </p>

            <p
              :if={@device_subscription_supported and !@current_device_subscribed}
              class="text-sm text-warning"
            >
              Turn on notifications to receive alerts and optimize your experience (and revenue).
            </p>

            <%!-- <p :if={@device_subscription_supported} class="text-sm text-base-content/60">
                📱 Total devices with notifications: {@total_devices_subscribed}
              </p> --%>
          </div>
        </div>
      </.surface_panel>

      <%= if @notification_preference.enabled do %>
        <.surface_panel>
          <h2 class={settings_panel_title_classes()}>
            <.icon name="hero-clock" class="w-5 h-5" /> Ad Offer Notification Times
          </h2>
          <p class="text-sm text-base-content/60 mb-4">
            Select the hours you'd like to be notified about available ads. Think about when your attention is available and alerts won't be annoying.
          </p>

          <div class="grid grid-cols-2 gap-4">
            <%!-- AM Column --%>
            <div>
              <h4 class="font-medium text-center mb-2 text-base-content/70">AM</h4>
              <div class="space-y-1">
                <%= for hour <- 0..11 do %>
                  <label class="flex items-center p-3 hover:bg-base-200/70 dark:hover:bg-base-300/35 rounded cursor-pointer">
                    <input
                      type="checkbox"
                      class="checkbox checkbox-primary w-7 h-7 mr-4"
                      checked={hour in @notification_preference.preferred_hours}
                      phx-click="toggle_hour"
                      phx-value-hour={hour}
                    />
                    <span class="text-lg">{format_hour(hour)}</span>
                  </label>
                <% end %>
              </div>
            </div>

            <%!-- PM Column --%>
            <div>
              <h4 class="font-medium text-center mb-2 text-base-content/70">PM</h4>
              <div class="space-y-1">
                <%= for hour <- 12..23 do %>
                  <label class="flex items-center p-3 hover:bg-base-200/70 dark:hover:bg-base-300/35 rounded cursor-pointer">
                    <input
                      type="checkbox"
                      class="checkbox checkbox-primary w-7 h-7 mr-4"
                      checked={hour in @notification_preference.preferred_hours}
                      phx-click="toggle_hour"
                      phx-value-hour={hour}
                    />
                    <span class="text-lg">{format_hour(hour)}</span>
                  </label>
                <% end %>
              </div>
            </div>
          </div>

          <%!-- Quick Presets --%>
          <div class="mt-4 flex flex-wrap gap-2">
            <p class="w-full text-sm font-medium text-base-content/70 mb-1">Quick presets:</p>
            <button class="btn btn-sm btn-outline" phx-click="preset" phx-value-preset="morning">
              Morning Person
            </button>
            <button class="btn btn-sm btn-outline" phx-click="preset" phx-value-preset="evening">
              Night Owl
            </button>
            <button class="btn btn-sm btn-outline" phx-click="preset" phx-value-preset="worker">
              9-to-5 Worker
            </button>
            <button class="btn btn-sm btn-outline" phx-click="preset" phx-value-preset="clear">
              Clear All
            </button>
          </div>
        </.surface_panel>

        <.surface_panel>
          <h2 class={settings_panel_title_classes()}>
            <.icon name="hero-moon" class="w-5 h-5" /> Quiet Hours
          </h2>
          <p class="text-sm text-base-content/60 mb-4">
            Block all notifications during these hours
          </p>

          <div class="grid grid-cols-2 gap-4">
            <form phx-change="update_quiet_start">
              <div class="form-control">
                <label class="label">
                  <span class="label-text">From</span>
                </label>
                <select name="hour" class="select select-bordered w-full">
                  <%= for hour <- 0..23 do %>
                    <option
                      value={hour}
                      selected={hour == time_to_hour(@notification_preference.quiet_hours_start)}
                    >
                      {format_hour(hour)}
                    </option>
                  <% end %>
                </select>
              </div>
            </form>

            <form phx-change="update_quiet_end">
              <div class="form-control">
                <label class="label">
                  <span class="label-text">Until</span>
                </label>
                <select name="hour" class="select select-bordered w-full">
                  <%= for hour <- 0..23 do %>
                    <option
                      value={hour}
                      selected={hour == time_to_hour(@notification_preference.quiet_hours_end)}
                    >
                      {format_hour(hour)}
                    </option>
                  <% end %>
                </select>
              </div>
            </form>
          </div>
        </.surface_panel>
      <% end %>
    </div>
    """
  end

  defp render_setting_content(%{selected_setting: "time_zone"} = assigns) do
    timezones = Timezones.list()

    # Use assigns if already set, otherwise calculate from user
    current_timezone =
      Map.get(assigns, :current_timezone) || assigns.current_scope.user.timezone ||
        Timezones.default()

    current_time =
      Map.get(assigns, :current_time) ||
        Qlarius.DateTime.current_time_in_timezone(current_timezone)

    assigns = assign(assigns, :timezones, timezones)
    assigns = assign(assigns, :current_timezone, current_timezone)
    assigns = assign(assigns, :current_time, current_time)

    ~H"""
    <div class="pb-8 w-full max-w-2xl mx-auto" id="timezone-settings" phx-hook="TimezoneDetector">
      <.surface_panel>
        <h2 class={settings_panel_title_classes()}>
          <.icon name="hero-globe-alt" class="w-5 h-5" /> Time Zone
        </h2>

        <p class="text-sm text-base-content/60 mb-4">
          Your time zone affects when you receive notifications and how dates are displayed throughout the app.
          All notification hours are in your local time.
        </p>

        <form phx-change="update_timezone">
          <div class="form-control">
            <label class="label">
              <span class="label-text text-lg">Select your time zone</span>
            </label>
            <select
              name="timezone"
              class="select select-bordered w-full text-lg"
            >
              <%= for {label, iana} <- @timezones do %>
                <option value={iana} selected={iana == @current_timezone}>
                  {label}
                </option>
              <% end %>
            </select>
          </div>
        </form>

        <div class={"mt-4 p-4 #{settings_inset_panel_classes()}"}>
          <p class="text-sm text-base-content/70 mb-1">Current time in your timezone:</p>
          <p class="text-2xl font-semibold text-primary">{@current_time}</p>
        </div>

        <div class="alert alert-info mt-4">
          <.icon name="hero-information-circle" class="w-5 h-5" />
          <span class="text-sm">
            Changing your timezone will update when notifications are sent and how all dates are displayed.
          </span>
        </div>
      </.surface_panel>
    </div>
    """
  end

  defp render_setting_content(%{selected_setting: "audio_alerts"} = assigns) do
    ~H"""
    <div
      class="pb-8 w-full max-w-2xl mx-auto"
      id="audio-alerts-settings"
      phx-hook="AudioAlertSettings"
    >
      <.surface_panel>
        <h2 class={settings_panel_title_classes()}>
          <.icon name="hero-speaker-wave" class="w-5 h-5" /> Audio Alerts
        </h2>

        <p class="text-sm text-base-content/60 mb-6">
          Control sound effects in the app. These settings are saved per device.
        </p>

        <div class="form-control">
          <div class={"flex items-center justify-between p-4 #{settings_inset_panel_classes()}"}>
            <div>
              <div class="text-lg font-medium text-base-content">Wallet Credit Sounds</div>
              <div class="text-sm text-base-content/60">
                Play a coin sound when your wallet balance increases
              </div>
            </div>
            <.local_toggle
              id="wallet-sounds-toggle"
              storage_key="wallet_credit_sounds"
            />
          </div>
        </div>

        <div class="alert alert-info mt-6">
          <.icon name="hero-information-circle" class="w-5 h-5" />
          <span class="text-sm">
            Audio settings are stored on this device only. You may have different settings on other devices.
          </span>
        </div>
      </.surface_panel>
    </div>
    """
  end

  defp render_setting_content(%{selected_setting: "tiqit_privacy"} = assigns) do
    ~H"""
    <div class="pb-8 w-full max-w-2xl mx-auto flex flex-col gap-4">
      <.surface_panel>
        <h2 class={settings_panel_title_classes()}>
          <.icon name="hero-shield-check" class="w-5 h-5" /> AutoFleet Timing
        </h2>

        <p class="text-sm text-base-content/60 mb-4">
          When a tiqit expires, it will automatically "fleet" after a grace period.
          Fleeting severs the link between you and the purchase — it becomes forgotten
          and unretrievable, preserving your privacy. This is the core of the "fleeting"
          philosophy in DFT.
        </p>

        <form phx-change="update_fleet_after_hours" class="space-y-1">
          <p class="text-sm font-medium text-base-content/70 mb-2">
            Grace period after expiration
          </p>
          <%= for {label, hours} <- fleet_after_hour_options() do %>
            <label class="flex items-center gap-3 cursor-pointer rounded-lg px-2 py-2.5 hover:bg-base-200/70 dark:hover:bg-base-300/35">
              <input
                type="radio"
                name="fleet_after_hours"
                value={hours}
                checked={@fleet_after_hours == hours}
                class="radio radio-primary"
              />
              <span class="text-base">{label}</span>
            </label>
          <% end %>
        </form>

        <div class="alert alert-info mt-6">
          <.icon name="hero-information-circle" class="w-5 h-5" />
          <span class="text-sm">
            You can always manually fleet a tiqit at any time, or keep it to
            prevent AutoFleet. Kept tiqits stay linked to your account until you choose
            to fleet them.
          </span>
        </div>
      </.surface_panel>
    </div>
    """
  end

  defp render_setting_content(%{selected_setting: "ai_connectors"} = assigns) do
    ~H"""
    <.live_component
      module={QlariusWeb.MeCPConnectorsPanel}
      id="ai-connectors-panel"
      current_scope={@current_scope}
    />
    """
  end

  defp render_setting_content(%{selected_setting: "me_file_tag_export"} = assigns) do
    ~H"""
    <.live_component
      module={QlariusWeb.MeFileTagExportPanel}
      id="me-file-tag-export-panel"
      current_scope={@current_scope}
    />
    """
  end

  defp render_setting_content(%{selected_setting: "qai"} = assigns) do
    ~H"""
    <div class="pb-8 w-full max-w-2xl mx-auto flex flex-col gap-4">
      <.surface_panel>
        <h2 class={settings_panel_title_classes()}>
          <.icon name="hero-chat-bubble-left-ellipsis" class="w-5 h-5" /> Qai Messaging
        </h2>

        <%= if @qai_connection && @qai_connection.status != "opted_out" do %>
          <div class="space-y-4">
            <div class="flex items-center justify-between gap-3">
              <div>
                <p class="text-sm font-semibold text-base-content flex items-center gap-2">
                  Status
                  <span class={[
                    "badge badge-sm",
                    if(Connection.active?(@qai_connection),
                      do: "badge-success",
                      else: "badge-warning"
                    )
                  ]}>
                    {String.capitalize(@qai_connection.status)}
                  </span>
                </p>
                <p class="text-xs text-base-content/60 mt-0.5">
                  Qai's number: {Messaging.formatted_phone_number()}
                </p>
              </div>
              <button
                type="button"
                phx-click="toggle_qai_messaging_pause"
                class="btn btn-outline btn-sm rounded-full"
              >
                {if Connection.active?(@qai_connection), do: "Pause alerts", else: "Resume alerts"}
              </button>
            </div>

            <div class="flex items-center justify-between gap-3 border-t border-base-content/10 pt-4">
              <div>
                <p class="text-sm font-medium text-base-content">Sponster ad alerts by text</p>
                <p class="text-xs text-base-content/60">
                  Well-behaved alerts when live offers are ready in your wallet.
                </p>
              </div>
              <.toggle
                id="qai-ad-alerts-toggle"
                checked={@qai_ad_preference && @qai_ad_preference.enabled}
                click="toggle_qai_ad_alerts"
              />
            </div>

            <div class="flex flex-wrap items-center gap-2 border-t border-base-content/10 pt-4">
              <.link navigate={~p"/text/qai"} class="btn btn-ghost btn-sm rounded-full">
                View Qai QR &amp; contact card
              </.link>
              <button
                type="button"
                phx-click="clear_qai_messages_history"
                data-confirm="Clear server-side Qai Messages thread history?"
                class="btn btn-ghost btn-sm rounded-full text-error"
              >
                Forget Messages history
              </button>
            </div>
          </div>
        <% else %>
          <div class="space-y-4">
            <p class="text-sm text-base-content/70">
              Connect Qai in Apple Messages or SMS to receive well-behaved Sponster ad alerts and chat with Qai anytime without opening the app.
            </p>
            <.link navigate={~p"/text/qai"} class="btn btn-primary rounded-full">
              <.icon name="hero-chat-bubble-left-ellipsis" class="w-4 h-4" /> Connect Qai in Messages
            </.link>
          </div>
        <% end %>
      </.surface_panel>

      <.surface_panel>
        <h2 class={settings_panel_title_classes()}>
          <.icon name="hero-clock" class="w-5 h-5" /> Qai Chat Fleeting
        </h2>

        <p class="text-sm text-base-content/60 mb-4">
          Control how long Qai remembers conversations on Qadabra servers before they automatically fleet.
        </p>

        <form phx-change="update_qai_chat_fleet_after_hours" class="space-y-1 mb-6">
          <p class="text-sm font-semibold text-base-content/80 mb-2">
            In-app Qai chats (default: 24 hrs)
          </p>
          <%= for {label, hours} <- qai_chat_fleet_options() do %>
            <label class="flex items-center gap-3 cursor-pointer rounded-lg px-2 py-2 hover:bg-base-200/70 dark:hover:bg-base-300/35">
              <input
                type="radio"
                name="qai_chat_fleet_after_hours"
                value={hours}
                checked={@qai_chat_fleet_after_hours == hours}
                class="radio radio-primary"
              />
              <span class="text-base">{label}</span>
            </label>
          <% end %>
        </form>

        <form
          phx-change="update_qai_messages_fleet_after_days"
          class="space-y-1 border-t border-base-content/10 pt-5"
        >
          <p class="text-sm font-semibold text-base-content/80 mb-2">
            Qai Messages thread (default: 14 days)
          </p>
          <%= for {label, days} <- qai_messages_fleet_options() do %>
            <label class="flex items-center gap-3 cursor-pointer rounded-lg px-2 py-2 hover:bg-base-200/70 dark:hover:bg-base-300/35">
              <input
                type="radio"
                name="qai_messages_fleet_after_days"
                value={days}
                checked={@qai_messages_fleet_after_days == days}
                class="radio radio-primary"
              />
              <span class="text-base">{label}</span>
            </label>
          <% end %>
        </form>
      </.surface_panel>
    </div>
    """
  end

  defp render_setting_content(_assigns), do: nil

  defp load_qai_setting_assigns(socket) do
    me_file = socket.assigns.current_scope.user.me_file

    socket
    |> assign(:selected_setting, "qai")
    |> assign(:qai_connection, Messaging.get_connection_by_me_file(me_file.id))
    |> assign(
      :qai_ad_preference,
      Notifications.get_preference(me_file.id, "qai_messages", "ad_count")
    )
    |> assign(:qai_chat_fleet_after_hours, Sessions.fleeting_hours(me_file))
    |> assign(:qai_messages_fleet_after_days, Sessions.messages_retention_days(me_file))
  end

  defp qai_chat_fleet_options do
    [
      {"6 hrs", 6},
      {"12 hrs", 12},
      {"24 hrs (default)", 24},
      {"48 hrs", 48},
      {"7 days", 168}
    ]
  end

  defp qai_messages_fleet_options do
    [
      {"1 day", 1},
      {"7 days", 7},
      {"14 days (default)", 14},
      {"30 days", 30}
    ]
  end

  defp format_hour(hour) do
    case hour do
      0 -> "12:00 AM"
      h when h < 12 -> "#{h}:00 AM"
      12 -> "12:00 PM"
      h -> "#{h - 12}:00 PM"
    end
  end

  defp time_to_hour(nil), do: 0
  defp time_to_hour(time), do: time.hour

  defp fleet_after_hour_options do
    [
      {"1 hr", 1},
      {"24 hrs", 24},
      {"48 hrs", 48},
      {"7 days", 168},
      {"30 days", 720}
    ]
  end

  defp settings_section_heading_classes do
    "text-lg font-bold tracking-tight text-base-content/50 mb-3"
  end

  defp settings_panel_title_classes do
    "text-xl font-bold tracking-tight text-base-content flex items-center gap-2 mb-4"
  end

  defp settings_list_classes do
    "list !mx-0 !rounded-none !shadow-none !bg-base-100 dark:!bg-base-100 divide-y divide-base-300/60 dark:divide-base-content/10"
  end

  defp settings_list_row_classes do
    "list-row cursor-pointer transition-all duration-200 !rounded-none hover:bg-base-200/70 dark:hover:bg-base-300/35"
  end

  defp settings_inset_panel_classes do
    "rounded-lg bg-base-200/60 dark:bg-base-300/40"
  end
end
