defmodule QlariusWeb.UserAuth do
  use QlariusWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Qlarius.Accounts
  alias Qlarius.Accounts.AdminApiTokens
  alias Qlarius.Accounts.Scope
  alias QlariusWeb.Plugs.HostAwareSession

  @remember_me_cookie "_qlarius_web_user_remember_me"
  @remember_me_base_options [
    sign: true,
    max_age: 60 * 60 * 24 * 60,
    http_only: true
  ]

  @doc "Signed remember-me cookie name (for lightweight session probes)."
  def remember_me_cookie, do: @remember_me_cookie

  # Remember-me cookie parity with the shared session cookie
  # (see `QlariusWeb.Plugs.HostAwareSession`): when the request is
  # served from a Qadabra-apex host the cookie is written with
  # `Domain=.qadabra.app` and `SameSite=None; Secure`, so a user who
  # checks "remember me" on `qlink.qadabra.app` stays signed in on
  # `qadabra.app` as well. On any other host (qlinkin.bio, localhost,
  # gigalixirapp.com, etc.) the cookie is host-scoped with
  # `SameSite=Lax`, matching the legacy behaviour.
  defp remember_me_options(conn) do
    if HostAwareSession.host_under_qadabra?(conn.host) do
      [
        domain: HostAwareSession.cross_subdomain_host(),
        same_site: "None",
        secure: true
      ] ++ @remember_me_base_options
    else
      [same_site: "Lax"] ++ @remember_me_base_options
    end
  end

  def log_in_user(conn, user, params \\ %{}) do
    user_return_to = get_session(conn, :user_return_to)

    conn = establish_user_session(conn, user, params)

    # Honor any `:user_return_to` in session. The implicit-store path
    # (`maybe_store_return_to/1`, below) still avoids stashing Qlink
    # `/@alias` paths so stale sessions don't redirect creators to
    # their own pages; but explicit return_to values — set by the
    # `AutoLoginController` from the sanitized `?return_to=` query
    # param — ARE trusted here, so cross-domain "Connect your wallet"
    # handoffs from `qlinkin.bio/@alias` land back on
    # `qlink.qadabra.app/@alias` after sign-in.
    if user_return_to do
      redirect(conn, to: user_return_to)
    else
      redirect(conn, to: ~p"/")
    end
  end

  @doc """
  Establishes an authenticated session for `user` *without* redirecting.

  This is the AuthSheet in-place sign-in path (see
  `docs/qlink_auth_refactor_plan.md` §5.9). After this call the conn has
  a fresh session cookie attached; the client then disconnects and
  reconnects its LiveView socket to pick up the new scope.

  Supported opts:

    * `:resume` — opaque resume intent string (e.g. `"tip:42"`). When
      provided, stashed in the session under `:qadabra_resume` so the
      post-reconnect LV mount can consume it.
    * `:remember_me` — boolean, writes the remember-me cookie (same
      semantics as `log_in_user/3`'s `"remember_me" => "true"` param).
  """
  def log_in_user_from_finalize(conn, user, opts \\ []) do
    remember_me_params =
      if Keyword.get(opts, :remember_me, true),
        do: %{"remember_me" => "true"},
        else: %{}

    conn = establish_user_session(conn, user, remember_me_params)

    case opts |> Keyword.get(:resume) |> Qlarius.Accounts.SurfaceDraft.stash_resume() do
      ticket when is_binary(ticket) -> put_session(conn, :qadabra_resume, ticket)
      _ -> delete_session(conn, :qadabra_resume)
    end
  end

  # Shared session-establishment steps used by both the classic
  # `log_in_user/3` redirect path and the finalize/in-place path. Kept
  # private so callers can't skip `track_sign_in/2` or the remember-me
  # cookie wiring.
  defp establish_user_session(conn, user, params) do
    token = Accounts.generate_user_session_token(user)
    sync_id = persistent_session_sync_id(conn)

    conn
    |> renew_session()
    |> put_session(:session_sync_id, sync_id)
    |> put_token_in_session(token)
    |> maybe_write_remember_me_cookie(token, params)
    |> track_sign_in(user)
    |> tap(fn _conn -> QlariusWeb.SessionSync.broadcast(sync_id, :authed) end)
  end

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}) do
    put_resp_cookie(conn, @remember_me_cookie, token, remember_me_options(conn))
  end

  defp maybe_write_remember_me_cookie(conn, _token, _params) do
    conn
  end

  defp renew_session(conn) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  defp track_sign_in(conn, user) do
    ip = QlariusWeb.Plugs.ClientIp.format_ip(conn.remote_ip)
    user_agent = get_req_header(conn, "user-agent") |> List.first()

    Accounts.update_user_sign_in_tracking(user, %{
      last_sign_in_at: DateTime.utc_now() |> DateTime.truncate(:second),
      last_sign_in_ip: ip,
      last_sign_in_user_agent: user_agent
    })

    conn
  end

  @doc """
  Clears the user's session (DB token, session cookie, remember-me
  cookie) and redirects to `/hi` by default. `/hi?reconnect=1` asks that
  page to prompt a reconnect.

  Pass `to: "/some/path"` to redirect somewhere else after logout —
  used by the Qlink-page "Log out" surface to drop the visitor back on
  the same Qlink page as an anonymous viewer.
  """
  def log_out_user(conn, opts \\ []) do
    redirect_to = Keyword.get(opts, :to, ~p"/hi?reconnect=1")

    conn
    |> clear_user_session()
    |> redirect(to: redirect_to)
  end

  @doc """
  Clears the Phoenix session / remember-me cookies and DB session token
  without redirecting. Used by the extension remote-logout path so the
  service worker can fan out a global disconnect as `204`.
  """
  def clear_user_session(conn) do
    user_token = get_session(conn, :user_token)
    sync_id = persistent_session_sync_id(conn)
    live_socket_id = get_session(conn, :live_socket_id)

    # Invalidate the DB token first so any early sibling reconnect cannot
    # restore the user from a still-present cookie value.
    user_token && Accounts.delete_user_session_token(user_token)

    # PubSub WHILE sibling LiveViews are still alive. They push_event a
    # client reconnect. Broadcasting `live_socket_id` disconnect *before*
    # this kills those processes and the tipjar/ads_ext siblings never
    # learn about logout.
    QlariusWeb.SessionSync.broadcast(sync_id, :anonymous)

    conn =
      conn
      |> renew_session()
      |> put_session(:session_sync_id, sync_id)
      |> delete_resp_cookie(@remember_me_cookie, delete_remember_me_options(conn))

    # Backstop for stray tabs after SessionSync push_event has had time
    # to flush over the socket.
    if live_socket_id do
      Task.start(fn ->
        Process.sleep(400)
        QlariusWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
      end)
    end

    conn
  end

  # Survives `renew_session/1` (which clears the session) so sibling
  # widget iframes stay on the same PubSub auth bus across login/logout.
  defp persistent_session_sync_id(conn) do
    case get_session(conn, :session_sync_id) do
      id when is_binary(id) and id != "" -> id
      _ -> Ecto.UUID.generate()
    end
  end

  # `delete_resp_cookie` only evicts a cookie whose `Domain`, `Path`,
  # and `Secure` attributes match the original `Set-Cookie`. On a
  # Qadabra-apex host the remember-me cookie was written with
  # `Domain=.qadabra.app`, so the deletion header must mirror that —
  # otherwise the browser treats the clear-cookie directive as
  # targeting a different (host-scoped) cookie and leaves the real
  # cross-subdomain cookie intact, silently keeping the user signed
  # in after logout.
  defp delete_remember_me_options(conn) do
    if HostAwareSession.host_under_qadabra?(conn.host) do
      [domain: HostAwareSession.cross_subdomain_host(), secure: true]
    else
      []
    end
  end

  def fetch_current_scope_for_user(conn, _opts) do
    {user_token, conn} = ensure_user_token(conn)
    user = user_token && Accounts.get_user_by_session_token(user_token)

    scope = if user, do: Scope.for_user(user), else: nil

    assign(conn, :current_scope, scope)
  end

  defp ensure_user_token(conn) do
    if token = get_session(conn, :user_token) do
      {token, conn}
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if token = conn.cookies[@remember_me_cookie] do
        {token, put_token_in_session(conn, token)}
      else
        {nil, conn}
      end
    end
  end

  defp put_token_in_session(conn, token) do
    conn
    |> put_session(:user_token, token)
    |> put_session(:live_socket_id, "users_sessions:#{Base.url_encode64(token)}")
  end

  def redirect_if_user_is_authenticated(conn, _opts) do
    mode = conn.params["mode"]

    if has_initialized_mefile?(conn.assigns[:current_scope]) && mode != "proxy" do
      conn
      |> redirect(to: already_signed_in_redirect_path(conn.params))
      |> halt()
    else
      conn
    end
  end

  # Honors `?return_to=` on the login entry point so already-logged-in
  # visitors arriving via a cross-domain CTA still land on the page
  # they were headed for, not the generic signed-in home page.
  defp already_signed_in_redirect_path(params) do
    case Qlarius.Qlink.Urls.sanitize_return_to(Map.get(params, "return_to")) do
      nil -> ~p"/home"
      path -> path
    end
  end

  def require_authenticated_user(conn, _opts) do
    if conn.assigns[:current_scope] do
      conn
    else
      if get_format(conn) == "json" do
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "unauthorized", message: "Authentication required"})
        |> halt()
      else
        conn
        |> put_flash(:error, "You must log in to access this page.")
        |> maybe_store_return_to()
        |> redirect(to: ~p"/connect")
        |> halt()
      end
    end
  end

  def require_authenticated_api_user(conn, _opts) do
    if conn.assigns[:current_scope] do
      conn
    else
      conn
      |> put_status(:unauthorized)
      |> json(%{error: "unauthorized", message: "Authentication required"})
      |> halt()
    end
  end

  def require_admin_user(conn, _opts) do
    scope = conn.assigns[:current_scope]

    if scope && scope.true_user && scope.true_user.role == "admin" do
      conn
    else
      conn
      |> put_flash(:error, "You must be an admin to access this page.")
      |> redirect(to: ~p"/")
      |> halt()
    end
  end

  @admin_api_guide "/api/admin/agent_guide"

  @doc """
  Resolves an admin catalog API caller.

  A bearer token wins. When the header is absent, the browser session is used
  so a signed-in admin can call the same JSON routes.
  """
  def fetch_admin_api_scope(conn, _opts) do
    case bearer_token(conn) do
      nil ->
        conn
        |> fetch_session()
        |> fetch_current_scope_for_user([])

      token ->
        case AdminApiTokens.authenticate(token) do
          {:ok, user, token} ->
            conn
            |> assign(:current_scope, %Scope{true_user: user, user: user})
            |> assign(:admin_api_token_label, token.label)

          {:error, :forbidden} ->
            conn
            |> assign(:current_scope, nil)
            |> assign(:admin_api_forbidden, true)

          :error ->
            conn
            |> assign(:current_scope, nil)
            |> assign(:admin_api_auth_failed, true)
        end
    end
  end

  def require_admin_api_user(conn, _opts) do
    scope = conn.assigns[:current_scope]

    cond do
      scope && scope.true_user && scope.true_user.role == "admin" ->
        conn

      conn.assigns[:admin_api_forbidden] ->
        conn
        |> put_status(403)
        |> json(%{error: "forbidden", message: "Admin role required", guide: @admin_api_guide})
        |> halt()

      scope && scope.true_user ->
        conn
        |> put_status(403)
        |> json(%{error: "forbidden", message: "Admin role required", guide: @admin_api_guide})
        |> halt()

      true ->
        conn
        |> put_status(401)
        |> json(%{
          error: "unauthorized",
          message:
            "Admin authentication required. Send an admin API token as Authorization: Bearer <token>.",
          guide: @admin_api_guide
        })
        |> halt()
    end
  end

  def put_trait_audit_label(conn, _opts) do
    Process.put(:trait_audit_label, conn.assigns[:admin_api_token_label] || "session")
    conn
  end

  @admin_read_limited_message "Too many admin reads. Batch lookups instead of calling one record at a time in parallel. Resolve zip codes with POST /api/admin/zip_codes/lookup."

  def rate_limit_admin_api_reads(conn, _opts) do
    if conn.method in ["GET", "HEAD"] do
      case bearer_token(conn) do
        nil ->
          conn

        token ->
          case Qlarius.AdminApi.ReadLimit.check(token) do
            :ok ->
              register_before_send(conn, fn conn ->
                Qlarius.AdminApi.ReadLimit.release(token)
                conn
              end)

            {:error, :rate_limited} ->
              conn
              |> put_resp_header("retry-after", "60")
              |> put_status(429)
              |> json(%{
                error: "rate_limited",
                message: @admin_read_limited_message,
                guide: @admin_api_guide <> "?topic=campaigns"
              })
              |> halt()
          end
      end
    else
      conn
    end
  end

  def rate_limit_admin_api_writes(conn, _opts) do
    if conn.method in ["GET", "HEAD", "OPTIONS"] do
      conn
    else
      user_id = conn.assigns.current_scope.true_user.id

      case Hammer.check_rate("admin_api_write:#{user_id}", 60_000, 60) do
        {:allow, _count} ->
          conn

        {:deny, _count} ->
          conn
          |> put_status(429)
          |> json(%{error: "rate_limited", message: "Too many writes"})
          |> halt()
      end
    end
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      [header | _] ->
        case String.split(header, " ", parts: 2) do
          ["Bearer", token] -> String.trim(token)
          ["bearer", token] -> String.trim(token)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    path = current_path(conn)

    # Don't store public pages like Qlink pages as return destinations
    if String.starts_with?(path, "/@") do
      conn
    else
      put_session(conn, :user_return_to, path)
    end
  end

  defp maybe_store_return_to(conn), do: conn

  def on_mount(:mount_current_scope, _params, session, socket) do
    {:cont, mount_current_scope(socket, session)}
  end

  @doc """
  Forces `current_scope` to `nil` regardless of session contents. Used on the
  public vanity host (qlinkin.bio) so that Qlink pages there are provably
  anonymous — no branch of the UI can render authed state even if a stray
  session token somehow reached the host. Pair this with the :browser_anon
  router pipeline which omits `:fetch_current_scope_for_user`.
  """
  def on_mount(:mount_anonymous_scope, _params, _session, socket) do
    {:cont, Phoenix.Component.assign(socket, :current_scope, nil)}
  end

  def on_mount(:ensure_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)
    has_scope = !!socket.assigns.current_scope
    has_user = has_scope && !!socket.assigns.current_scope.true_user

    if has_user do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "You must log in to access this page.")
        |> Phoenix.LiveView.redirect(to: ~p"/connect")

      {:halt, socket}
    end
  end

  def on_mount(:ensure_admin, _params, session, socket) do
    socket = mount_current_scope(socket, session)
    scope = socket.assigns[:current_scope]

    if scope && scope.true_user && scope.true_user.role == "admin" do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "You must be an admin to access this page.")
        |> Phoenix.LiveView.redirect(to: ~p"/")

      {:halt, socket}
    end
  end

  def on_mount(:redirect_if_user_is_authenticated, params, session, socket) do
    socket = mount_current_scope(socket, session)
    mode = Map.get(params, "mode")

    if has_initialized_mefile?(socket.assigns.current_scope) && mode != "proxy" do
      {:halt, Phoenix.LiveView.redirect(socket, to: already_signed_in_redirect_path(params))}
    else
      {:cont, socket}
    end
  end

  def on_mount(:require_initialized_mefile, _params, _session, socket) do
    scope = socket.assigns.current_scope

    cond do
      has_initialized_mefile?(scope) ->
        {:cont, socket}

      scope.true_user && scope.true_user.role == "admin" &&
          scope.user && scope.user.id != scope.true_user.id ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(
           :error,
           "The active proxy user does not have an initialized MeFile."
         )
         |> Phoenix.LiveView.redirect(to: ~p"/admin/proxy_users")}

      true ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:info, "Please complete your registration")
         |> Phoenix.LiveView.redirect(to: ~p"/connect")}
    end
  end

  def on_mount(:require_admin_or_proxy, _params, _session, socket) do
    scope = socket.assigns.current_scope

    if scope.true_user.role == "admin" || scope.proxy? do
      {:cont, socket}
    else
      {:halt,
       socket
       |> Phoenix.LiveView.put_flash(:error, "Unauthorized access")
       |> Phoenix.LiveView.push_navigate(to: ~p"/")}
    end
  end

  defp has_initialized_mefile?(%Scope{true_user: %{}, user: %{me_file: me_file}})
       when not is_nil(me_file) do
    Qlarius.YouData.MeFiles.is_initialized?(me_file)
  end

  defp has_initialized_mefile?(_), do: false

  # Read the session on every mount. `assign_new` would keep the previous
  # user when this process mounts again after Disconnect.
  defp mount_current_scope(socket, session) do
    user_token = session["user_token"]
    user = user_token && Accounts.get_user_by_session_token(user_token)

    socket
    |> Phoenix.Component.assign(:current_scope, if(user, do: Scope.for_user(user)))
    |> Phoenix.Component.assign(:is_mobile, Map.get(session, "is_mobile", false))
  end
end
