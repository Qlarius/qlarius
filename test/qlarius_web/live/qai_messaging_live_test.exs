defmodule QlariusWeb.QaiMessagingLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Accounts.UserProxy
  alias Qlarius.Notifications
  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Adapters.Local
  alias Qlarius.Qai.Sessions
  alias Qlarius.Repo
  alias Qlarius.YouData.Traits.Trait

  @sheet "#connect-auth-sheet"

  setup do
    Local.clear()

    for {key, value} <- [bypass_phone_verification: true, skip_carrier_validation: true] do
      previous = Application.get_env(:qlarius, key)
      Application.put_env(:qlarius, key, value)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:qlarius, key),
          else: Application.put_env(:qlarius, key, previous)
      end)
    end

    Repo.insert!(%Trait{
      id: 1,
      trait_name: "Sex",
      input_type: "text",
      display_order: 1,
      modified_by: 0,
      added_by: 0
    })

    Repo.insert!(%Trait{
      id: 4,
      trait_name: "Home Zip Code",
      input_type: "text",
      display_order: 1,
      modified_by: 0,
      added_by: 0
    })

    Repo.insert!(%Trait{
      id: 93,
      trait_name: "Age",
      input_type: "text",
      display_order: 1,
      modified_by: 0,
      added_by: 0
    })

    male =
      Repo.insert!(%Trait{
        id: 3,
        parent_trait_id: 1,
        trait_name: "Male",
        input_type: "text",
        display_order: 1,
        modified_by: 0,
        added_by: 0
      })

    Repo.insert!(%Trait{
      id: 200_004,
      parent_trait_id: 4,
      trait_name: "78701",
      meta_1: "Austin, TX",
      meta_2: "STANDARD",
      input_type: "text",
      display_order: 1,
      modified_by: 0,
      added_by: 0
    })

    age =
      Repo.insert!(%Trait{
        id: 200_093,
        parent_trait_id: 93,
        trait_name: to_string(Qlarius.YouData.MeFiles.calculate_age(~D[1990-01-15])),
        input_type: "text",
        display_order: 1,
        modified_by: 0,
        added_by: 0
      })

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "live-qai-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+15550108100",
        sex_trait_id: male.id,
        age_trait_id: age.id
      })

    me_file = Accounts.get_me_file_by_user_id(user.id)

    %{user: user, me_file: me_file, male: male, age: age}
  end

  describe "/text/qai (QaiConnectLive)" do
    test "shows clean text handoff with subtle sign-in/register footer link for signed-out visitors",
         %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/text/qai")

      assert html =~ "Message Qai"
      assert html =~ "Open Messages"
      assert html =~ "Yo%20Qai"
      assert html =~ "<svg"
      assert html =~ "New to Qadabra?"

      assert has_element?(
               view,
               ~s(#standalone-qai-connect-auth-prompt a[href="/connect?return_to=/text/qai"]),
               "Sign in or create an account"
             )

      refute html =~ "Connected in Messages"
    end

    test "renders Message Qai handoff card and flips live to connected state via MeFile PubSub",
         %{
           conn: conn,
           user: user,
           me_file: me_file
         } do
      conn = log_in_user(conn, user)
      {:ok, view, html} = live(conn, ~p"/text/qai")

      assert html =~ "Message Qai"
      assert html =~ "I&#39;m Qai, your Personal AI concierge for all things Qadabra."
      assert html =~ "Yo%20Qai"
      assert html =~ "<svg"
      refute html =~ "qadabra.app"
      refute html =~ "Sign in or create an account"

      {:ok, connection} =
        Messaging.upsert_connection(me_file.id, %{
          status: "active",
          connected_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      Messaging.broadcast_connection_updated(connection)

      assert render(view) =~ "Connected in Messages"
      assert render(view) =~ "Continue to Qadabra"
    end
  end

  describe "AuthSheet :signup_welcome on /connect" do
    test "shows direct welcome with Qai first step, Builder link, and deferred finalize",
         %{conn: conn} do
      Qlarius.System.set_global_variable("STRONG_START_SURVEY_ID", "77")

      {:ok, view, _html} = live(conn, ~p"/connect")

      view |> with_target(@sheet) |> render_hook("update_mobile", %{"value" => "5550108200"})
      view |> element("#{@sheet} form") |> render_submit()
      view |> with_target(@sheet) |> render_hook("verify_code", %{"code" => "000000"})

      view |> element("#{@sheet} button[phx-click='signup_intro_continue']") |> render_click()

      view
      |> with_target(@sheet)
      |> render_click("select_base_name", %{"base_name" => "bright-cedar"})

      view |> with_target(@sheet) |> render_click("select_number", %{"number" => "8200"})
      view |> element("#{@sheet} button[phx-click='signup_next']") |> render_click()

      view |> with_target(@sheet) |> render_click("select_sex", %{"sex_id" => "3"})

      view
      |> with_target(@sheet)
      |> render_click("update_birthdate", %{"month" => "01", "day" => "15", "year" => "1990"})

      view
      |> with_target(@sheet)
      |> render_click("lookup_zip_code", %{"zip" => "78701"})

      view |> element("#{@sheet} button[phx-click='signup_next']") |> render_click()

      view
      |> with_target(@sheet)
      |> render_click("toggle_confirmation", %{"checked" => "true"})

      view
      |> with_target(@sheet)
      |> render_click("toggle_legal_confirmation", %{"checked" => "true"})

      html = view |> element("#{@sheet} button[phx-click='submit_signup']") |> render_click()

      assert html =~ "Welcome, bright-cedar-8200"
      assert html =~ "Your Qadabra MeFile and wallet are ready."
      assert html =~ "Meet Qai, your Qadabra concierge"
      assert html =~ "Tag the Essentials in your MeFile"
      assert html =~ ~s(phx-value-navigate_to="/me_file_builder")
      assert html =~ "Check Sponster ads"

      assert_push_event(view, "qadabra:finalize-auth", %{defer_reconnect: true, token: token})
      assert is_binary(token)

      html = view |> element("#{@sheet} button[phx-click='welcome_show_qai']") |> render_click()
      assert html =~ "Message Qai"
      assert html =~ "Yo%20Qai"
    end

    test "embedded signup_welcome_panel shows the Qadabra squares logo and content CTAs" do
      html =
        render_component(&QlariusWeb.Components.AuthSteps.signup_welcome_panel/1,
          welcome_context: :embedded,
          connect_brand: :tiqit,
          alias: "tiqit-reader-99",
          target: nil,
          show_qai_card: false,
          connected: false,
          essentials_href: "/me_file_builder?survey_id=77"
        )

      assert html =~ ~s(src="/images/qadabra_logo_squares_color.svg")
      assert html =~ "Stay and continue here"
      assert html =~ "Optimize my account"
      assert html =~ "You've got ads!"
      refute html =~ "—"
    end

    test "embedded signup_welcome_panel renders bouncing ellipses while ads are loading and amount once loaded" do
      loading_html =
        render_component(&QlariusWeb.Components.AuthSteps.signup_welcome_panel/1,
          welcome_context: :embedded,
          connect_brand: :tiqit,
          alias: "tiqit-reader-99",
          target: nil,
          show_qai_card: false,
          ads_loading: true,
          essentials_href: "/me_file_builder?survey_id=77"
        )

      assert loading_html =~ ~s(data-testid="welcome-ads-loading")
      assert loading_html =~ "welcome-ads-dots"
      assert loading_html =~ "Matching and loading your first ads..."
      refute loading_html =~ "Matching is still warming up"

      loaded_html =
        render_component(&QlariusWeb.Components.AuthSteps.signup_welcome_panel/1,
          welcome_context: :embedded,
          connect_brand: :tiqit,
          alias: "tiqit-reader-99",
          target: nil,
          show_qai_card: false,
          ads_loading: true,
          welcome_snapshot: %{
            funds: Decimal.new("3.00"),
            funds_positive?: true,
            ads_amount: Decimal.new("0.85"),
            ads_count: 2,
            ads_positive?: true,
            ads_pending?: false
          },
          essentials_href: "/me_file_builder?survey_id=77"
        )

      assert loaded_html =~ "$0.85"

      assert loaded_html =~
               "Your wallet is pre-funded with funds to spend. You are ready to buy your media."

      assert loaded_html =~
               "Additional funds are available from your personal sponsors excited to buy your attention."

      refute loaded_html =~ "—"
      refute loaded_html =~ ~s(data-testid="welcome-ads-loading")

      settled_html =
        render_component(&QlariusWeb.Components.AuthSteps.signup_welcome_panel/1,
          welcome_context: :embedded,
          connect_brand: :tiqit,
          alias: "tiqit-reader-99",
          target: nil,
          show_qai_card: false,
          ads_loading: false,
          essentials_href: "/me_file_builder?survey_id=77"
        )

      assert settled_html =~ "Matching is still warming up"
      refute settled_html =~ ~s(data-testid="welcome-ads-loading")
    end
  end

  describe "/qai (QaiLive) Messages prompt and pinned Messages thread" do
    test "shows connect banner when unconnected and pinned Messages thread once connected", %{
      conn: conn,
      user: user,
      me_file: me_file
    } do
      {:ok, _grant} = Qai.enable(me_file.id, user.id)
      conn = log_in_user(conn, user)

      {:ok, view, html} = live(conn, ~p"/qai")
      assert html =~ "Text Qai in Messages"
      assert html =~ ~s(href="/text/qai")

      {:ok, connection} =
        Messaging.upsert_connection(me_file.id, %{
          status: "active",
          connected_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })

      {:ok, msg_session} = Sessions.get_or_create_messages_session(me_file.id)
      {:ok, _} = Sessions.add_message(msg_session, "assistant", "Yo! Qai is live in Messages.")

      Messaging.broadcast_connection_updated(connection)

      html = render(view)
      refute html =~ "Text Qai in Messages"
      assert html =~ "Qai Messages"

      html = view |> element("button[phx-click='open_messages_thread']") |> render_click()
      assert html =~ "Yo! Qai is live in Messages."
      assert html =~ "14d fleeting"
    end
  end

  describe "/settings (UserSettingsLive) MeFile-scoped Qai & Push settings (with proxy isolation)" do
    test "updates Qai fleeting durations on MeFile and isolates active proxy preferences", %{
      conn: conn,
      user: admin,
      me_file: admin_me_file,
      male: male,
      age: age
    } do
      {:ok, %{user: proxy}} =
        Accounts.register_new_user(%{
          alias: "proxy-settings-#{System.unique_integer([:positive])}",
          date_of_birth: ~D[1990-01-01],
          sex_trait_id: male.id,
          age_trait_id: age.id
        })

      proxy_me_file = Accounts.get_me_file_by_user_id(proxy.id)

      Repo.insert!(%UserProxy{
        true_user_id: admin.id,
        proxy_user_id: proxy.id,
        active: true
      })

      # Log in as admin — Scope automatically activates the proxy persona
      conn = log_in_user(conn, admin)
      {:ok, view, html} = live(conn, ~p"/settings?setting=qai")

      assert html =~ "Qai Messaging"
      assert html =~ "In-app Qai chats"
      assert html =~ "Qai Messages thread"

      view
      |> form("form[phx-change='update_qai_chat_fleet_after_hours']", %{
        "qai_chat_fleet_after_hours" => "48"
      })
      |> render_change()

      view
      |> form("form[phx-change='update_qai_messages_fleet_after_days']", %{
        "qai_messages_fleet_after_days" => "30"
      })
      |> render_change()

      # Saved onto proxy's MeFile; admin's own MeFile remains at defaults
      reloaded_proxy_mf = Repo.reload!(proxy_me_file)
      reloaded_admin_mf = Repo.reload!(admin_me_file)
      assert reloaded_proxy_mf.qai_chat_fleet_after_hours == 48
      assert reloaded_proxy_mf.qai_messages_fleet_after_days == 30
      assert reloaded_admin_mf.qai_chat_fleet_after_hours == 24
      assert reloaded_admin_mf.qai_messages_fleet_after_days == 14

      # Push notification preferences also save to proxy's MeFile
      {:ok, notif_view, _html} = live(conn, ~p"/settings?setting=notifications")

      notif_view
      |> element("button[phx-click='preset'][phx-value-preset='morning']")
      |> render_click()

      assert Notifications.get_preference(proxy_me_file.id, "web_push", "ad_count").preferred_hours ==
               [6, 7, 8, 9, 10]

      assert is_nil(Notifications.get_preference(admin_me_file.id, "web_push", "ad_count"))
    end
  end
end
