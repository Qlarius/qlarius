defmodule QlariusWeb.ConnectAuthSheetTest do
  # Mutates application env (phone verification bypass), so not async.
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Accounts.{Acknowledgements, UserAcknowledgement}
  alias Qlarius.Repo
  alias Qlarius.YouData.Traits.Trait

  @sheet "#connect-auth-sheet"

  setup do
    for {key, value} <- [bypass_phone_verification: true, skip_carrier_validation: true] do
      previous = Application.get_env(:qlarius, key)
      Application.put_env(:qlarius, key, value)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:qlarius, key),
          else: Application.put_env(:qlarius, key, previous)
      end)
    end

    trait = fn attrs ->
      Repo.insert!(
        struct(
          Trait,
          Map.merge(%{input_type: "text", display_order: 1, modified_by: 0, added_by: 0}, attrs)
        )
      )
    end

    trait.(%{id: 1, trait_name: "Sex"})
    trait.(%{id: 93, trait_name: "Age"})
    trait.(%{id: 200_002, parent_trait_id: 1, trait_name: "Female"})
    trait.(%{id: 3, parent_trait_id: 1, trait_name: "Male", display_order: 2})
    trait.(%{id: 200_093, parent_trait_id: 93, trait_name: "25-34"})

    :ok
  end

  # Each test uses its own number: send_code allows 3 sends per number per 10 minutes.
  defp enter_phone(view, digits) do
    view |> with_target(@sheet) |> render_hook("update_mobile", %{"value" => digits})
    view |> element("#{@sheet} form") |> render_submit()
  end

  defp verify(view),
    do: view |> with_target(@sheet) |> render_hook("verify_code", %{"code" => "000000"})

  test "a new number goes phone, code, welcome, alias, then data", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/connect")
    assert html =~ "Connect via mobile"

    html = enter_phone(view, "5550104242")
    assert html =~ "Enter your code"
    assert html =~ "555-010-4242"

    html = verify(view)
    assert html =~ "is new here"

    html =
      view |> element("#{@sheet} button[phx-click='signup_intro_continue']") |> render_click()

    assert html =~ "Build your alias"
    assert html =~ "Step 1 of 3"

    view
    |> with_target(@sheet)
    |> render_click("select_base_name", %{"base_name" => "calm-river"})

    html = view |> with_target(@sheet) |> render_click("select_number", %{"number" => "4242"})
    assert html =~ "calm-river-4242"

    html = view |> element("#{@sheet} button[phx-click='signup_next']") |> render_click()
    assert html =~ "Basic data"
    assert html =~ "Step 2 of 3"
    assert html =~ "Female"

    html = view |> element("#{@sheet} button[phx-click='signup_back']") |> render_click()
    assert html =~ "Build your alias"
    assert html =~ "calm-river-4242"
  end

  test "sensitive signup records the tap and the checked policy versions with the new MeFile",
       %{conn: conn} do
    Repo.get!(Trait, 1) |> Ecto.Changeset.change(sensitivity_score: 2) |> Repo.update!()

    for {id, parent, name} <- [
          {4, nil, "Home Zip Code"},
          {200_004, 4, "78701"},
          {200_094, 93, to_string(Qlarius.YouData.MeFiles.calculate_age(~D[1990-03-10]))}
        ] do
      Repo.insert!(%Trait{
        id: id,
        parent_trait_id: parent,
        trait_name: name,
        meta_1: "Austin, TX",
        meta_2: "STANDARD",
        input_type: "text",
        display_order: 1,
        modified_by: 0,
        added_by: 0
      })
    end

    conn =
      conn
      |> put_req_header("user-agent", "Signup test")
      |> put_req_header("x-real-ip", "192.0.2.1")

    {:ok, view, _} = live(conn, ~p"/connect")
    enter_phone(view, "5550108723")
    verify(view)
    click = fn event, params -> view |> with_target(@sheet) |> render_click(event, params) end
    click.("signup_intro_continue", %{})
    click.("select_base_name", %{"base_name" => "quiet-lake"})
    click.("select_number", %{"number" => "8723"})
    click.("signup_next", %{})
    assert has_element?(view, "#signup-sensitivity-notice", Acknowledgements.notice().title)
    refute has_element?(view, "#auth-sex-select")
    view |> element("#signup-sensitivity-notice-start", "I understand") |> render_click()
    assert has_element?(view, "#auth-sex-select")
    refute has_element?(view, "[data-sensitivity-score]")
    click.("select_sex", %{"sex_id" => "3"})
    click.("update_birthdate", %{"month" => "03", "day" => "10", "year" => "1990"})
    click.("lookup_zip_code", %{"zip" => "78701"})
    click.("signup_next", %{})
    click.("toggle_confirmation", %{"checked" => "true"})
    click.("submit_signup", %{})
    refute Repo.exists?(UserAcknowledgement)

    assert has_element?(
             view,
             "a[href='#{Acknowledgements.privacy_policy().url}']",
             "Privacy Policy"
           )

    assert has_element?(
             view,
             "a[href='#{Acknowledgements.terms().url}']",
             "Terms of Service"
           )

    click.("toggle_legal_confirmation", %{"checked" => "true"})
    click.("submit_signup", %{})

    user = Accounts.get_user_by_alias("quiet-lake-8723")
    file = Accounts.get_me_file_by_user_id(user.id)
    terms = Repo.get_by!(UserAcknowledgement, kind: "terms_agreed", me_file_id: file.id)
    assert terms.user_id == user.id
    assert terms.ip == "192.0.2.1"
    assert terms.user_agent == "Signup test"
    assert terms.privacy_policy_version == Acknowledgements.privacy_policy().version
    assert terms.terms_version == Acknowledgements.terms().version
    assert Acknowledgements.notice_seen?(file.id)
    assert Repo.aggregate(UserAcknowledgement, :count) == 2
  end

  test "a known number signs in", %{conn: conn} do
    {:ok, _} =
      Accounts.register_new_user(%{
        alias: "known-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+15550107777",
        sex_trait_id: 200_002,
        age_trait_id: 200_093
      })

    {:ok, view, _html} = live(conn, ~p"/connect")
    enter_phone(view, "5550107777")
    html = verify(view)

    assert html =~ "Signing you in"
    assert_push_event(view, "qadabra:finalize-auth", %{token: token})
    assert is_binary(token)
  end

  test "Different number returns to the phone step and keeps the number", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/connect")
    enter_phone(view, "5550104243")

    html = view |> element("#{@sheet} button[phx-click='back_to_phone']") |> render_click()
    assert html =~ "Connect via mobile"
    assert html =~ ~s(value="555-010-4243")
  end

  test "Resend code stays on the code step and restarts its countdown", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/connect")
    html = enter_phone(view, "5550104244")
    assert html =~ ~s(id="connect-auth-sheet-resend-1")
    assert html =~ ~s(phx-hook="ResendCountdown")

    html = view |> element("#connect-auth-sheet-resend-1") |> render_click()
    assert html =~ "Enter your code"
    assert html =~ ~s(id="connect-auth-sheet-resend-2")
  end

  test "a short number is refused with a message", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/connect")
    html = enter_phone(view, "55501")

    assert html =~ "Enter a valid 10-digit number."
    assert html =~ "Connect via mobile"
  end

  test "task-first routing sends a new direct account to the task and skips the chooser",
       %{conn: conn} do
    previous = Application.get_env(:qlarius, :task_first_routing)
    Application.put_env(:qlarius, :task_first_routing, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :task_first_routing),
        else: Application.put_env(:qlarius, :task_first_routing, previous)
    end)

    insert_signup_traits()

    {:ok, view, _} = live(conn, ~p"/connect?return_to=/text/qai&utm_brand=sponster")
    finish_signup(view, "5550109191", "bright-path", "9191")

    refute render(view) =~ "Meet Qai"
    assert_push_event(view, "qadabra:finalize-auth", %{defer_reconnect: true})
    assert_push_event(view, "qadabra:complete-auth-reconnect", %{navigate_to: "/text/qai"})
    assert Accounts.get_user_by_alias("bright-path-9191")
  end

  test "task-first routing leaves the popup welcome in place", %{conn: conn} do
    previous = Application.get_env(:qlarius, :task_first_routing)
    Application.put_env(:qlarius, :task_first_routing, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :task_first_routing),
        else: Application.put_env(:qlarius, :task_first_routing, previous)
    end)

    insert_signup_traits()

    {:ok, view, _} = live(conn, ~p"/connect?popup=1")
    html = finish_signup(view, "5550109192", "calm-path", "9192")

    assert html =~ "Welcome"
    assert html =~ "got funds!"
    assert html =~ "got ads!"
    assert html =~ ~s(data-testid="welcome-ads-loading")
    assert html =~ "Stay and continue here"
    assert html =~ "Optimize my account"
    refute html =~ "—"
    refute html =~ "Meet Qai"
    refute html =~ "Open Qai in new tab"
  end

  test "content welcome animates ad loading until PubSub or settle refresh completes", %{
    conn: conn
  } do
    insert_signup_traits()

    {:ok, view, _} = live(conn, ~p"/connect?popup=1&return_to=/tiqit/arqade/29")
    html = finish_signup(view, "5550109206", "pulse-path", "9206")

    assert html =~ ~s(data-testid="welcome-ads-loading")
    refute html =~ "Matching is still warming up"

    Phoenix.LiveView.send_update(view.pid, QlariusWeb.Components.AuthSheet,
      id: "connect-auth-sheet",
      refresh_welcome_snapshot: true
    )

    mid_html = render(view)
    assert mid_html =~ ~s(data-testid="welcome-ads-loading")

    Phoenix.LiveView.send_update(view.pid, QlariusWeb.Components.AuthSheet,
      id: "connect-auth-sheet",
      refresh_welcome_snapshot: true,
      settle_welcome_ads_loading: true
    )

    settled_html = render(view)
    refute settled_html =~ ~s(data-testid="welcome-ads-loading")
    assert settled_html =~ "Matching is still warming up"
  end

  test "content welcome stay action closes the modal without opening a new tab", %{
    conn: conn
  } do
    insert_signup_traits()

    {:ok, view, _} = live(conn, ~p"/connect?popup=1&return_to=/tiqit/arqade/29")
    finish_signup(view, "5550109201", "content-path", "9201")

    html =
      view
      |> with_target(@sheet)
      |> render_click("complete_welcome", %{"action" => "content"})

    refute html =~ "Meet Qai"
    refute_push_event(view, "qadabra:content-welcome-handoff", %{})
    assert_push_event(view, "qadabra:complete-auth-reconnect", %{navigate_to: nil})
  end

  test "content welcome optimize action opens app Home in a new tab and completes on handoff done",
       %{conn: conn} do
    insert_signup_traits()

    {:ok, view, _} = live(conn, ~p"/connect?popup=1&return_to=/tiqit/arqade/29")
    finish_signup(view, "5550109202", "setup-path", "9202")

    view
    |> with_target(@sheet)
    |> render_click("complete_welcome", %{"action" => "setup"})

    assert_push_event(view, "qadabra:content-welcome-handoff", %{
      action: "setup",
      url: url
    })

    assert url =~ "/home?"
    assert url =~ "next=setup"
    assert url =~ "return_to=" <> URI.encode_www_form("/tiqit/arqade/29")
    refute_push_event(view, "qadabra:complete-auth-reconnect", %{})

    view |> with_target(@sheet) |> render_click("welcome_handoff_done", %{})
    assert_push_event(view, "qadabra:complete-auth-reconnect", %{navigate_to: nil})
  end

  test "blocked optimize handoff keeps the welcome sheet with a fallback link", %{conn: conn} do
    insert_signup_traits()

    {:ok, view, _} = live(conn, ~p"/connect?popup=1&return_to=/tiqit/arqade/29")
    finish_signup(view, "5550109203", "blocked-path", "9203")

    view
    |> with_target(@sheet)
    |> render_click("complete_welcome", %{"action" => "setup"})

    html =
      view
      |> with_target(@sheet)
      |> render_click("welcome_handoff_blocked", %{"action" => "setup"})

    assert html =~ "The new tab was blocked"
    assert html =~ "Open Qadabra"
    assert html =~ "Stay on this page"
    assert html =~ "from=content_welcome"
  end

  test "publisher origin_url is preferred over a widget return_to on optimize handoff", %{
    conn: conn
  } do
    insert_signup_traits()

    origin = "http://127.0.0.1:8765/publisher.html"

    path =
      "/connect?popup=1&return_to=/widgets/ads_ext/SPLIT&origin_url=" <>
        URI.encode_www_form(origin)

    {:ok, view, _} = live(conn, path)

    finish_signup(view, "5550109204", "publisher-path", "9204")

    view
    |> with_target(@sheet)
    |> render_click("complete_welcome", %{"action" => "setup"})

    assert_push_event(view, "qadabra:content-welcome-handoff", %{
      action: "setup",
      url: setup_url
    })

    assert setup_url =~ "next=setup"
    assert setup_url =~ "origin_url=" <> URI.encode_www_form(origin)
    refute setup_url =~ "widgets"
    refute setup_url =~ "return_to="
  end

  test "widget-only return_to does not become a handoff destination", %{conn: conn} do
    insert_signup_traits()

    {:ok, view, _} = live(conn, ~p"/connect?popup=1&return_to=/widgets/ads_ext/SPLIT")
    finish_signup(view, "5550109205", "widget-path", "9205")

    view
    |> with_target(@sheet)
    |> render_click("complete_welcome", %{"action" => "setup"})

    assert_push_event(view, "qadabra:content-welcome-handoff", %{
      action: "setup",
      url: url
    })

    refute url =~ "return_to="
    refute url =~ "widgets"
    assert url =~ "from=content_welcome"
  end

  test "task-first routing sends a returning direct account back to the task", %{conn: conn} do
    previous = Application.get_env(:qlarius, :task_first_routing)
    Application.put_env(:qlarius, :task_first_routing, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :task_first_routing),
        else: Application.put_env(:qlarius, :task_first_routing, previous)
    end)

    {:ok, _} =
      Accounts.register_new_user(%{
        alias: "return-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+15550109193",
        sex_trait_id: 200_002,
        age_trait_id: 200_093
      })

    {:ok, view, _} = live(conn, ~p"/connect?return_to=/wallet")
    enter_phone(view, "5550109193")
    html = verify(view)

    assert html =~ "Signing you in"
    refute html =~ "Meet Qai"
    assert_push_event(view, "qadabra:finalize-auth", %{defer_reconnect: true})
    assert_push_event(view, "qadabra:complete-auth-reconnect", %{navigate_to: "/wallet"})
  end

  test "task-first routing restores a protected page stored before Connect", %{conn: conn} do
    previous = Application.get_env(:qlarius, :task_first_routing)
    Application.put_env(:qlarius, :task_first_routing, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :task_first_routing),
        else: Application.put_env(:qlarius, :task_first_routing, previous)
    end)

    insert_signup_traits()

    conn = init_test_session(conn, %{"user_return_to" => "/wallet"})
    {:ok, view, _} = live(conn, ~p"/connect")
    finish_signup(view, "5550109194", "steady-path", "9194")

    refute render(view) =~ "Meet Qai"
    assert_push_event(view, "qadabra:complete-auth-reconnect", %{navigate_to: "/wallet"})
  end

  test "task-first routing leaves a returning account with no task on the existing sign-in",
       %{conn: conn} do
    previous = Application.get_env(:qlarius, :task_first_routing)
    Application.put_env(:qlarius, :task_first_routing, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :task_first_routing),
        else: Application.put_env(:qlarius, :task_first_routing, previous)
    end)

    {:ok, _} =
      Accounts.register_new_user(%{
        alias: "plain-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+15550109195",
        sex_trait_id: 200_002,
        age_trait_id: 200_093
      })

    {:ok, view, _} = live(conn, ~p"/connect?utm_brand=sponster")
    enter_phone(view, "5550109195")
    html = verify(view)

    assert html =~ "Signing you in"
    refute html =~ "Meet Qai"
    assert_push_event(view, "qadabra:finalize-auth", payload)
    refute payload[:defer_reconnect]
    refute_push_event(view, "qadabra:complete-auth-reconnect", %{})
  end

  test "a failed finalize stays on the code step", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/connect")
    enter_phone(view, "5550109196")

    html =
      view |> with_target(@sheet) |> render_hook("auth:finalize_failed", %{"reason" => "network"})

    assert html =~ "Something went wrong finishing sign-in"
    refute html =~ "Meet Qai"
    refute html =~ "Creating your account"
  end

  test "a new direct account with no task and no ads skips the chooser for Home", %{conn: conn} do
    previous = Application.get_env(:qlarius, :task_first_routing)
    Application.put_env(:qlarius, :task_first_routing, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :task_first_routing),
        else: Application.put_env(:qlarius, :task_first_routing, previous)
    end)

    insert_signup_traits()

    {:ok, view, _} = live(conn, ~p"/connect")
    finish_signup(view, "5550109197", "open-path", "9197")

    refute render(view) =~ "Meet Qai"
    assert_push_event(view, "qadabra:finalize-auth", %{defer_reconnect: true})
    assert_push_event(view, "qadabra:complete-auth-reconnect", %{navigate_to: "/home"})
  end

  test "signup intro adapts copy for direct, publisher, and qlink entry contexts", %{conn: conn} do
    {:ok, direct_view, _} = live(conn, ~p"/connect")
    enter_phone(direct_view, "5550109201")
    direct_html = verify(direct_view)

    assert direct_html =~ "Let&#39;s set you up and fund your wallet."
    assert direct_html =~ "connect to the entire Qadabra suite."

    {:ok, pub_view, _} =
      live(conn, ~p"/connect?origin_url=https://publisher.example/article/1")

    enter_phone(pub_view, "5550109202")
    pub_html = verify(pub_view)

    assert pub_html =~ "get you right back to the great content you came for."
    assert pub_html =~ "connects you here and anywhere else you see Qadabra."

    {:ok, qlink_view, _} = live(conn, ~p"/connect?return_to=/@creator-demo")
    enter_phone(qlink_view, "5550109203")
    qlink_html = verify(qlink_view)

    assert qlink_html =~ "get you right back to supporting this creator."
    assert qlink_html =~ "connects you with creators and publishers anywhere you see Qadabra."
  end

  defp insert_signup_traits do
    age = Qlarius.YouData.MeFiles.calculate_age(~D[1990-03-10]) |> to_string()

    unless Repo.get(Trait, 4) do
      Repo.insert!(%Trait{
        id: 4,
        trait_name: "Home Zip Code",
        input_type: "text",
        display_order: 1,
        modified_by: 0,
        added_by: 0
      })
    end

    for {id, parent, name, meta_2} <- [
          {200_004, 4, "78701", "STANDARD"},
          {200_094, 93, age, nil}
        ] do
      unless Repo.get(Trait, id) do
        Repo.insert!(%Trait{
          id: id,
          parent_trait_id: parent,
          trait_name: name,
          meta_1: "Austin, TX",
          meta_2: meta_2,
          input_type: "text",
          display_order: 1,
          modified_by: 0,
          added_by: 0
        })
      end
    end
  end

  defp finish_signup(view, phone, base, number) do
    enter_phone(view, phone)
    verify(view)
    click = fn event, params -> view |> with_target(@sheet) |> render_click(event, params) end
    click.("signup_intro_continue", %{})
    click.("select_base_name", %{"base_name" => base})
    click.("select_number", %{"number" => number})
    click.("signup_next", %{})
    click.("select_sex", %{"sex_id" => "3"})
    click.("update_birthdate", %{"month" => "03", "day" => "10", "year" => "1990"})
    click.("lookup_zip_code", %{"zip" => "78701"})
    click.("signup_next", %{})
    click.("toggle_confirmation", %{"checked" => "true"})
    click.("toggle_legal_confirmation", %{"checked" => "true"})
    click.("submit_signup", %{})
  end
end
