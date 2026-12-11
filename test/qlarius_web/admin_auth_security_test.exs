defmodule QlariusWeb.AdminAuthSecurityTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Accounts.UserProxy
  alias Qlarius.Repo
  alias QlariusWeb.UserAuth

  defp register_user!(prefix, role) do
    n = System.unique_integer([:positive])

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "#{prefix}-#{n}",
        role: role,
        date_of_birth: ~D[1990-01-01],
        mobile_number:
          "+1555#{rem(n, 9_000_000) |> Integer.to_string() |> String.pad_leading(7, "0")}"
      })

    if role == "admin" do
      user |> Ecto.Changeset.change(role: "admin") |> Repo.update!()
    else
      user
    end
  end

  describe "removed POST /login/create_session endpoint" do
    test "returns 404 and never creates a session from a raw user_id", %{conn: conn} do
      admin = register_user!("sec-admin", "admin")

      conn = post(conn, "/login/create_session", %{"user_id" => to_string(admin.id)})

      assert conn.status == 404
      refute Map.get(conn.private, :plug_session, %{})["user_token"]
      refute Map.has_key?(conn.resp_cookies, UserAuth.remember_me_cookie())
    end

    test "UserSessionCreateController module is removed" do
      refute Code.ensure_loaded?(QlariusWeb.UserSessionCreateController)
    end
  end

  describe "admin route authorization requires true_user.role == \"admin\"" do
    test "rejects unauthenticated requests to admin controllers, LiveViews, and admin API" do
      for path <- [
            "/admin/traits_index",
            "/admin/recipients",
            "/admin/marketers",
            "/admin/mefile_inspector",
            "/admin/proxy_users",
            "/admin/qai_guides",
            "/creators_cont"
          ] do
        conn = get(build_conn(), path)
        assert redirected_to(conn) == ~p"/connect"
      end

      api_conn = get(build_conn(), "/api/admin/marketers")
      assert %{"error" => "unauthorized"} = json_response(api_conn, 401)
    end

    test "rejects authenticated non-admin users across admin controllers, LiveViews, /proxy_users, and admin API" do
      regular_user = register_user!("sec-regular", "user")

      for path <- [
            "/admin/traits_index",
            "/admin/recipients",
            "/admin/marketers",
            "/admin/mefile_inspector",
            "/admin/proxy_users",
            "/admin/qai_guides",
            "/creators_cont"
          ] do
        conn =
          build_conn()
          |> log_in_user(regular_user)
          |> get(path)

        assert redirected_to(conn) == ~p"/"
      end

      proxy_conn =
        build_conn()
        |> log_in_user(regular_user)
        |> get("/proxy_users")

      assert redirected_to(proxy_conn) in [~p"/", ~p"/connect"]

      api_conn =
        build_conn()
        |> log_in_user(regular_user)
        |> get("/api/admin/marketers")

      assert %{"error" => "forbidden"} = json_response(api_conn, 403)
    end

    test "UserAuth.on_mount(:ensure_admin) halts unauthenticated and non-admin sockets, allows true admin even with active proxy" do
      regular_user = register_user!("sec-lv-user", "user")
      admin = register_user!("sec-lv-admin", "admin")
      proxy_user = register_user!("sec-lv-proxy", "user")

      Repo.insert!(%UserProxy{
        true_user_id: admin.id,
        proxy_user_id: proxy_user.id,
        active: true
      })

      base_socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, flash: %{}},
        private: %{live_temp: %{}}
      }

      assert {:halt, _} = UserAuth.on_mount(:ensure_admin, %{}, %{}, base_socket)

      regular_token = Accounts.generate_user_session_token(regular_user)

      assert {:halt, _} =
               UserAuth.on_mount(
                 :ensure_admin,
                 %{},
                 %{"user_token" => regular_token},
                 base_socket
               )

      admin_token = Accounts.generate_user_session_token(admin)

      assert {:cont, socket} =
               UserAuth.on_mount(
                 :ensure_admin,
                 %{},
                 %{"user_token" => admin_token},
                 base_socket
               )

      assert socket.assigns.current_scope.true_user.id == admin.id
      assert socket.assigns.current_scope.true_user.role == "admin"
      assert socket.assigns.current_scope.user.id == proxy_user.id
    end

    test "allows true admin (even while proxying a non-admin user) into admin LiveViews" do
      admin = register_user!("sec-proxy-admin", "admin")
      proxy_user = register_user!("sec-proxied", "user")

      Repo.insert!(%UserProxy{
        true_user_id: admin.id,
        proxy_user_id: proxy_user.id,
        active: true
      })

      conn = build_conn() |> log_in_user(admin)
      assert {:ok, _view, html} = live(conn, ~p"/admin/proxy_users")
      assert html =~ proxy_user.alias
    end

    test "every /admin and /creators_cont live_session mounts :ensure_admin" do
      admin_live_sessions =
        QlariusWeb.Router.__routes__()
        |> Enum.filter(fn route ->
          String.starts_with?(route.path, "/admin") or
            String.starts_with?(route.path, "/creators_cont")
        end)
        |> Enum.filter(fn route ->
          is_map(route.metadata[:phoenix_live_view]) or
            is_tuple(route.metadata[:phoenix_live_view])
        end)

      assert admin_live_sessions != []

      for route <- admin_live_sessions do
        {_mod, _action, _opts, %{extra: %{on_mount: on_mounts}}} =
          route.metadata[:phoenix_live_view]

        assert Enum.any?(on_mounts, fn
                 %{id: {UserAuth, :ensure_admin}} -> true
                 _ -> false
               end),
               "Expected #{route.path} to mount {QlariusWeb.UserAuth, :ensure_admin}, got: #{inspect(on_mounts)}"
      end
    end
  end

  describe "/register?mode=proxy requires an authenticated admin" do
    test "redirects unauthenticated and non-admin visitors to /connect" do
      assert {:error, {:live_redirect, %{to: "/connect"}}} =
               live(build_conn(), "/register?mode=proxy")

      regular_user = register_user!("sec-reg-user", "user")

      assert {:error, {:live_redirect, %{to: "/connect"}}} =
               build_conn()
               |> log_in_user(regular_user)
               |> live("/register?mode=proxy")
    end
  end
end
