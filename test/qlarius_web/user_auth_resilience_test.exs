defmodule QlariusWeb.UserAuthResilienceTest do
  use QlariusWeb.ConnCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.Accounts.{User, UserProxy}
  alias Qlarius.Repo

  defp insert_user_without_mefile(attrs \\ %{}) do
    attrs =
      Map.merge(
        %{alias: "no-mefile-#{System.unique_integer([:positive])}"},
        attrs
      )

    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert!()
  end

  describe "unauthenticated API and extension routes" do
    test "GET /api/push/vapid-public-key returns 401 JSON without crashing on flash", %{
      conn: conn
    } do
      conn = get(conn, ~p"/api/push/vapid-public-key")

      assert %{"error" => "unauthorized"} = json_response(conn, 401)
    end

    test "GET /api/extension/ad_count returns 401 JSON without crashing on flash", %{conn: conn} do
      conn = get(conn, ~p"/api/extension/ad_count")

      assert %{"error" => "unauthorized"} = json_response(conn, 401)
    end

    test "POST /api/push/subscribe returns 401 JSON without crashing on flash", %{conn: conn} do
      conn = post(conn, ~p"/api/push/subscribe", %{subscription: %{}})

      assert %{"error" => "unauthorized"} = json_response(conn, 401)
    end

    test "browser routes still redirect to /connect with flash", %{conn: conn} do
      for path <- ["/home", "/settings", "/admin/global_variables"] do
        conn = get(build_conn(), path)
        assert redirected_to(conn) == ~p"/connect"
        assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "You must log in"
      end

      _ = conn
    end
  end

  describe "signed-in user without a MeFile" do
    test "API routes succeed without 500", %{conn: conn} do
      prev_vapid = Application.get_env(:qlarius, :vapid_public_key)
      Application.put_env(:qlarius, :vapid_public_key, "test-vapid-key")

      on_exit(fn ->
        if is_nil(prev_vapid) do
          Application.delete_env(:qlarius, :vapid_public_key)
        else
          Application.put_env(:qlarius, :vapid_public_key, prev_vapid)
        end
      end)

      user = insert_user_without_mefile()
      authed = log_in_user(conn, user)

      ad_count_conn = get(authed, ~p"/api/extension/ad_count")
      assert %{"ads_count" => 0, "offered_amount" => amount} = json_response(ad_count_conn, 200)
      assert amount == 0.0

      vapid_conn = get(authed, ~p"/api/push/vapid-public-key")
      assert %{"publicKey" => "test-vapid-key"} = json_response(vapid_conn, 200)
    end

    test "/home and /settings redirect to /connect without 500 or redirect loop", %{conn: conn} do
      user = insert_user_without_mefile()
      authed = log_in_user(conn, user)

      home_conn = get(authed, ~p"/home")
      assert redirected_to(home_conn) == ~p"/connect"

      settings_conn = get(authed, ~p"/settings")
      assert redirected_to(settings_conn) == ~p"/connect"

      # Landing on /connect must not bounce back to /home.
      connect_conn = get(authed, ~p"/connect")
      assert html_response(connect_conn, 200)
    end

    test "admin without a MeFile can reach admin pages and session-authed admin API", %{
      conn: conn
    } do
      admin = insert_user_without_mefile(%{role: "admin"})
      authed = log_in_user(conn, admin)

      gv_conn = get(authed, ~p"/admin/global_variables")
      assert html_response(gv_conn, 200)

      guide_conn = get(authed, ~p"/api/admin/agent_guide")
      assert response(guide_conn, 200) != ""
    end

    test "admin with an active proxy lacking a MeFile reaches admin routes and is routed to /admin/proxy_users from /home",
         %{conn: conn} do
      {:ok, %{user: admin}} =
        Accounts.register_new_user(%{
          alias: "admin-proxy-test-#{System.unique_integer([:positive])}",
          role: "admin",
          date_of_birth: ~D[1990-01-01]
        })

      proxy_user = insert_user_without_mefile()

      %UserProxy{}
      |> UserProxy.changeset(%{
        true_user_id: admin.id,
        proxy_user_id: proxy_user.id,
        active: true
      })
      |> Repo.insert!()

      authed = log_in_user(conn, admin)

      assert html_response(get(authed, ~p"/admin/global_variables"), 200)
      assert response(get(authed, ~p"/api/admin/agent_guide"), 200) != ""
      assert redirected_to(get(authed, ~p"/home")) == ~p"/admin/proxy_users"
      assert html_response(get(authed, ~p"/admin/proxy_users"), 200)
    end
  end
end
