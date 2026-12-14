defmodule QlariusWeb.Admin.RegistrationWalkthroughLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Qlarius.WidgetAuthFixtures

  alias Qlarius.Qai.Messaging.Adapters.{Local, Sendblue}
  alias Qlarius.Repo
  alias QlariusWeb.Admin.RegistrationWalkthroughLive
  alias QlariusWeb.Components.AdminSidebar

  @path "/admin/registration_walkthrough"

  test "anonymous visitors are sent to Connect", %{conn: conn} do
    assert redirected_to(get(conn, @path)) == ~p"/connect"
  end

  test "regular users cannot open the guide or see the shortcut", %{conn: conn} do
    user = registered_user_fixture()
    assert redirected_to(get(log_in_user(conn, user), @path)) == ~p"/"

    refute render_component(&AdminSidebar.sidebar/1,
             current_user: user,
             current_path: "/creators"
           ) =~
             @path
  end

  describe "admin walkthrough" do
    setup %{conn: conn} do
      admin = registered_user_fixture() |> Ecto.Changeset.change(role: "admin") |> Repo.update!()
      %{conn: log_in_user(conn, admin)}
    end

    test "marks the current sidebar item and keeps fixture steps manual", %{conn: conn} do
      {:ok, view, _html} = live(conn, @path)
      assert has_element?(view, "#admin-sidebar-nav a[href='#{@path}'][aria-current=page]")
      assert has_element?(view, "h1", "Registration walkthrough")
      assert has_element?(view, "main", "signed-out private window")
      assert has_element?(view, "main", "A new tab shares your admin session")

      for title <- [
            "Friend referral",
            "Qlink tip",
            "InstaTip",
            "Tipjar",
            "Popup handoff",
            "Gift",
            "Share"
          ] do
        assert has_element?(view, "article:not([id]) h3", title)
      end

      assert has_element?(view, "#widgets", "/widgets/insta_tip?split_code=SPLIT")
      assert has_element?(view, "#widgets", "/widgets/ads_ext/SPLIT")
      assert has_element?(view, "#widgets", "?utm_brand=tiqit&ref=CODE")
      refute has_element?(view, "article:not([id]) :is(a, button)")
      refute has_element?(view, "main form")
    end

    test "copies only the same-origin visitor URLs, including their query strings", %{conn: conn} do
      conn = get(conn, "https://walk.example.org:8443#{@path}?irrelevant=yes")
      doc = html_response(conn, 200) |> Floki.parse_document!()
      scenarios = Floki.find(doc, "main article[id]")

      paths =
        for scenario <- scenarios do
          [path] = Floki.attribute(scenario, "a[rel='noopener noreferrer']", "href")
          [target] = Floki.attribute(scenario, "button[phx-hook=CopyToClipboard]", "data-target")

          assert Floki.attribute(scenario, "input##{target}", "value") == [
                   "https://walk.example.org:8443" <> path
                 ]

          assert Phoenix.Router.route_info(
                   QlariusWeb.Router,
                   "GET",
                   URI.parse(path).path,
                   conn.host
                 ) != :error

          path
        end

      assert Enum.sort(paths) ==
               Enum.sort(~w(
                 /connect /connect /wallet /connect?utm_brand=tiqit&return_to=/text/qai
                 /connect?utm_brand=youdata /connect?utm_brand=sponster /connect?utm_brand=tiqit
                 /connect?utm_brand=qlink /connect?utm_brand=qai /connect?return_to=/text/qai
                 /tiqit/arqade /widgets/arqade /text/qai /go/connect /home
               ))

      {:ok, view, _html} = live(conn)
      render_hook(view, "copy_success", %{})
      assert has_element?(view, "#copy-first-visit")
    end

    test "non-dev builds keep local details out even with bypass and a local adapter", %{
      conn: conn
    } do
      configure(:bypass_phone_verification, true)
      configure(:qai_messaging, adapter: Local, allow_local_webhooks: true)
      {:ok, view, html} = live(conn, @path <> "?dev=true")
      assert has_element?(view, "main", "Verification can send a real SMS")
      assert has_element?(view, "#first-visit", "welcome chooser")
      assert has_element?(view, "#home", "standard Home suggestions")
      refute html =~ "/dev/qai_messages"
      refute has_element?(view, "#registration-walkthrough", "000000")
      refute has_element?(view, "#registration-walkthrough", "555-123-4568")
    end

    test "reflects the routing and setup switches, including holdouts", %{conn: conn} do
      configure(:task_first_routing, true)
      configure(:task_first_followup, true)

      configure(:auth_sheet,
        on_qlink_page: true,
        on_qlinkin_bio: false,
        on_widget_standalone: true
      )

      {:ok, view, _html} = live(conn, @path)
      assert has_element?(view, "#first-visit", "skips the chooser")
      assert has_element?(view, "#home", "Later pauses")
      assert has_element?(view, "#widgets", "Qlinkin.bio: Off")
      assert has_element?(view, "#widgets", "Widgets: On")

      configure(:task_first_cohort, :internal)
      {:ok, restricted, _html} = live(conn, @path)
      assert has_element?(restricted, "#walkthrough-flags", "Cohort only")
      assert has_element?(restricted, "main", "Holdouts keep the chooser")
    end
  end

  test "dev instructions require the actual verification and simulator settings" do
    configure(:bypass_phone_verification, true)
    configure(:qai_messaging, adapter: Local, allow_local_webhooks: true)
    local = render_component(&RegistrationWalkthroughLive.instructions/1, dev: true)
    assert local =~ "000000"
    assert local =~ "Avoid 555-123-4568"
    assert local =~ "/dev/qai_messages"

    configure(:bypass_phone_verification, false)
    configure(:qai_messaging, adapter: Sendblue)
    live_sms = render_component(&RegistrationWalkthroughLive.instructions/1, dev: true)
    assert live_sms =~ "real SMS"
    refute live_sms =~ "000000"
    refute live_sms =~ "/dev/qai_messages"
  end

  defp configure(key, value) do
    previous = Application.fetch_env(:qlarius, key)
    Application.put_env(:qlarius, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:qlarius, key, old)
        :error -> Application.delete_env(:qlarius, key)
      end
    end)
  end
end
