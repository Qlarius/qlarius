defmodule QlariusWeb.Router do
  use QlariusWeb, :router

  import QlariusWeb.UserAuth
  import QlariusWeb.Layouts, only: [set_current_path: 2]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug QlariusWeb.Plugs.EnsureSessionSyncId
    plug QlariusWeb.Plugs.StorePWASession
    plug QlariusWeb.Plugs.StoreReferralCode
    plug QlariusWeb.Plugs.StoreSignupIntent
    plug :fetch_live_flash
    plug :put_root_layout, html: {QlariusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug QlariusWeb.Plugs.MobileDetection
    plug :fetch_current_scope_for_user
    plug :allow_iframe
    plug :set_current_path
  end

  pipeline :playback_position do
    plug :accepts, ["html", "json"]
  end

  pipeline :public_link_preview do
    plug :accepts, ["html"]
  end

  pipeline :widgets do
    plug :accepts, ["html"]
    plug :fetch_session
    plug QlariusWeb.Plugs.EnsureSessionSyncId, accept_query: true
    plug QlariusWeb.Plugs.StoreSignupIntent
    plug :fetch_live_flash
    plug :put_root_layout, html: {QlariusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug QlariusWeb.Plugs.MobileDetection
    plug :fetch_current_scope_for_user
    plug :allow_iframe
    plug :mark_embed_document
    plug :set_current_path
  end

  pipeline :share_fork do
    plug QlariusWeb.Plugs.EnsureShareFork
  end

  # Surface-only pipeline for the in-app-browser escape feature. Runs
  # `InAppBrowserDetection` and nothing else, and is attached **only**
  # to the Qlink route scopes below — the only surface that renders
  # the escape UI (`QlinkPage.Show`). Keeps the plug out of the shared
  # `:browser`/`:widgets` pipelines so it can't touch the main-app
  # session cookie on unrelated hosts, and makes the "this runs on
  # Qlink pages" intent explicit at the router level. The plug also
  # carries an internal host guard as a second line of defense; see
  # `QlariusWeb.Plugs.InAppBrowserDetection` for details.
  pipeline :iab_detection do
    plug QlariusWeb.Plugs.InAppBrowserDetection
  end

  # Anonymous browser pipeline for the public Qlink share surface
  # (qlinkin.bio). Deliberately omits `:fetch_current_scope_for_user` and
  # the PWA/referral/mobile session-mutating plugs so responses can be
  # edge-cached by Cloudflare regardless of whether a visitor has a stale
  # session cookie from qadabra.app. Pair this in the router with
  # `{QlariusWeb.UserAuth, :mount_anonymous_scope}` in the live_session's
  # `on_mount` so LiveView also starts with `current_scope: nil`.
  pipeline :browser_anon do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {QlariusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :allow_iframe
  end

  pipeline :admin do
    plug :put_layout, {QlariusWeb.Layouts, :admin}
    plug :require_authenticated_user
    plug :require_admin_user
  end

  # Marketer management is org-scoped, not public. `current_marketer` is stored
  # in the session by `CurrentMarketerController` and validated against
  # `marketer_users` in `CurrentMarketer.on_mount`, so an authenticated user still only reaches orgs
  # they belong to — admins reach all of them.
  pipeline :marketer do
    plug :put_layout, {QlariusWeb.Layouts, :admin}
    plug :require_authenticated_user
  end

  pipeline :require_auth do
    plug :require_authenticated_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :auto_login do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {QlariusWeb.Layouts, :root}
    plug :put_secure_browser_headers
  end

  # Based on https://elixirforum.com/t/how-to-embed-a-liveview-via-iframe/65066
  # CSP lives in QlariusWeb.SecurityHeaders; this plug only adds the
  # x-frame-options strip needed for routes that serve iframeable content.
  defp allow_iframe(conn, _opts) do
    conn
    |> delete_resp_header("x-frame-options")
    |> put_resp_header(
      "content-security-policy",
      QlariusWeb.SecurityHeaders.content_security_policy()
    )
  end

  # Widget pages render inside third-party iframes and must not paint a page
  # background over the host site.
  defp mark_embed_document(conn, _opts), do: assign(conn, :embed_document, true)

  # ------ QLINK SHARE HOST (qlinkin.bio) ------
  #
  # Interactive, auth-capable view of a creator's Qlink page. Uses the
  # full `:browser` pipeline so the host-scoped session cookie (see
  # `QlariusWeb.Plugs.HostAwareSession` — qlinkin.bio cookies stay
  # host-scoped, they are NOT shared with `.qadabra.app`) is read and
  # `current_scope` is populated for any visitor who has signed in on
  # qlinkin.bio before. Anonymous visitors still get the page; the
  # `AuthSheet` LiveComponent (gated behind
  # `:auth_sheet[:on_qlinkin_bio]`) authenticates them in place via
  # `POST /auth/finalize_session` below without a cross-host redirect.
  #
  # Prior to B6 this scope used the `:browser_anon` pipeline +
  # `:mount_anonymous_scope` hook so all responses were cacheable at
  # the Cloudflare edge. That changed in B6: responses on this host
  # can now carry `Set-Cookie` headers. **Production rollout of the
  # AuthSheet on this host (setting `on_qlinkin_bio: true`) requires
  # a Cloudflare cache rule that bypasses cache when the
  # `_qlarius_key` cookie is present on the request**, otherwise
  # authed visitors may be served cached anonymous responses.
  # See `docs/qlink_auth_refactor_plan.md` §B6.
  #
  # The catch-all `match :* /*path` at the bottom ensures any non-Qlink
  # path on qlinkin.bio (including the bare root) redirects to the
  # Qadabra marketing site's Qlink landing page. That keeps this host
  # single-purpose and prevents accidental exposure of app routes.
  #
  # **Multi-domain routing:** Declarations that exist only in the
  # unscoped `scope` (e.g. `/jump/...` next to `AdsLive`) are **not**
  # reached for this host if the path is matched here first (including
  # by the catch-all). Any user-facing same-origin path used on
  # qlinkin (links, `fetch`, CSRF) must be mounted **in this `host:`
  # block** before `match :* /*path` — or use an absolute URL to
  # another host with a separate auth design.
  #
  # IMPORTANT: Must be defined BEFORE any unrestricted (non-`host:`)
  # scope that also claims `/` (e.g. the HiLive `/` route), because
  # Phoenix router matches in definition order.

  # AuthSheet `POST /auth/finalize_session` for qlinkin.bio. Declared
  # BEFORE the main qlinkin.bio scope below so its `match :* /*path`
  # catch-all doesn't shadow the path. Uses the JSON `:auth_finalize`
  # pipeline (not `:browser`) because the client is a JS `fetch()`
  # with `Accept: application/json`.
  scope "/auth", QlariusWeb.Auth, host: ["qlinkin.bio", "www.qlinkin.bio"] do
    pipe_through [:auth_finalize]

    post "/extension_token", ExtensionExchangeController, :mint
    post "/invalidate_extension_token", ExtensionExchangeController, :invalidate
  end

  scope "/auth", QlariusWeb.Auth, host: ["qlinkin.bio", "www.qlinkin.bio"] do
    pipe_through [:auth_exchange]

    post "/finalize_session", FinalizeSessionController, :create
    post "/extension_exchange", ExtensionExchangeController, :create
  end

  # Cheap authed? probe — session cookie only, no Scope.for_user/1.
  scope "/auth", QlariusWeb.Auth, host: ["qlinkin.bio", "www.qlinkin.bio"] do
    pipe_through [:auth_session_probe]

    get "/session_status", ExtensionExchangeController, :session_status
  end

  # CSRF-free: authenticated by the extension vault token itself.
  scope "/auth", QlariusWeb.Auth, host: ["qlinkin.bio", "www.qlinkin.bio"] do
    pipe_through [:auth_extension_remote]

    post "/extension_remote_logout", ExtensionExchangeController, :remote_logout
  end

  scope "/", QlariusWeb, host: ["qlinkin.bio", "www.qlinkin.bio"] do
    pipe_through [:browser, :iab_detection]

    live_session :public_qlinkin_bio,
      on_mount: [
        {QlariusWeb.UserAuth, :mount_current_scope},
        {QlariusWeb.InAppBrowserMount, :assign_in_app_browser}
      ] do
      live "/@:alias", QlinkPage.Show, :show
    end

    # Logout explicitly mounted for qlinkin.bio because the catch-all
    # below would otherwise shadow the non-host-scoped `/logout`
    # declared later in the router.
    delete "/logout", UserSessionController, :delete

    # Three-tap ad jump page + `POST /jump/collect` (same as main app, lines ~405–406).
    # `~p"/jump/…"` in OfferHTML is same-host; see **Multi-domain routing** note above —
    # the catch-all would otherwise eat `/jump/*` on this host. AdJumpPageController.
    scope "/" do
      # Parent `scope` is `QlariusWeb` — unqualified controller names resolve under it.
      # Parent already has `pipe_through :browser` — add auth only
      # (Phoenix disallows listing :browser again in a nested scope).
      pipe_through [:require_auth]

      get "/jump/:id", AdJumpPageController, :jump
      post "/jump/collect", AdJumpPageController, :collect
    end

    get "/", QlinkRedirectController, :landing
    match :*, "/*path", QlinkRedirectController, :not_found
  end

  # ------ QLINK INTERACT HOST (qlink.qadabra.app) ------
  #
  # Authed/interactive mirror of the Qlink page. Uses the full `:browser`
  # pipeline so the shared `.qadabra.app` session cookie is read and
  # `current_scope` is populated for logged-in visitors. Anonymous
  # visitors that reach this host still get the same page but rendered
  # with an "Connect your wallet" CTA that routes to the standard
  # Qadabra login flow.
  #
  # `localhost` and `127.0.0.1` keep the `/@alias` route reachable in
  # local dev; `qlarius.gigalixirapp.com` keeps it working on the
  # existing Gigalixir hostname during the DNS migration.
  scope "/", QlariusWeb,
    host: [
      "qlink.qadabra.app",
      "localhost",
      "127.0.0.1",
      "qlarius.gigalixirapp.com"
    ] do
    pipe_through [:browser, :iab_detection]

    live_session :public_qlink_authed,
      on_mount: [
        {QlariusWeb.UserAuth, :mount_current_scope},
        {QlariusWeb.InAppBrowserMount, :assign_in_app_browser}
      ] do
      live "/@:alias", QlinkPage.Show, :show
    end
  end

  # ------ APEX → QLINK INTERACT REDIRECT ------
  #
  # The apex host (qadabra.app) is reserved for the main authed app.
  # Qlink pages are canonical under the qlink.qadabra.app subdomain, but
  # visitors sometimes type or paste links against the apex. Rather than
  # 404, send them to the canonical interact URL (which preserves
  # session because it shares the `.qadabra.app` cookie domain).
  scope "/", QlariusWeb, host: ["qadabra.app", "www.qadabra.app"] do
    pipe_through [:browser_anon]

    get "/@:alias", QlinkRedirectController, :to_interact
  end

  # ------ MARKETER ROUTES ------

  scope "/marketer", QlariusWeb do
    pipe_through [:browser, :marketer]

    resources "/media_old", MediaPieceController
    post "/select/:marketer_id", CurrentMarketerController, :select

    live_session :marketer,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_authenticated},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/campaigns", Live.Marketers.CampaignsManagerLive, :index
      live "/traits", Live.Marketers.TraitsManagerLive, :index
      live "/traits/new", Live.Marketers.TraitsManagerLive, :new_trait_group

      live "/traits/:id/topics/:parent_trait_id",
           Live.Marketers.TraitsManagerLive,
           :edit_topic

      live "/targets", Live.Marketers.TargetsManagerLive, :index
      live "/targets/:id/edit", Live.Marketers.TargetsManagerLive, :edit
      live "/targets/:id/inspect", Live.Marketers.TargetsManagerLive, :inspect
      live "/sequences", Live.Marketers.SequencesManagerLive, :index

      live "/media", Live.Marketers.MediaPieceLive, :index
      live "/media/new", Live.Marketers.MediaPieceLive, :new
      live "/media/:id/edit", Live.Marketers.MediaPieceLive, :edit
    end
  end

  # ------ /MARKETER ROUTES ------

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:qlarius, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      post "/lv-debug", QlariusWeb.Dev.LiveViewDebugController, :create
      live "/qai_messages", QlariusWeb.Dev.QaiMessagesSimulatorLive, :index
      live "/content_welcome_handoff", QlariusWeb.Dev.ContentWelcomeHandoffLive, :index

      live_dashboard "/dashboard", metrics: QlariusWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  scope "/widgets", QlariusWeb.Widgets do
    pipe_through [:widgets]

    get "/content/:id", ContentController, :show

    live_session :widgets,
      on_mount: [
        {QlariusWeb.UserAuth, :mount_current_scope},
        # Hands cookieless (token-backed) authed mounts a renewable widget
        # token; see `WidgetSocket`.
        QlariusWeb.WidgetSessionHooks,
        {QlariusWeb.Layouts, :set_current_path},
        # Seed `@base_path = "/widgets"` for every LV in this
        # scope. Arcade LVs read it to build same-scope internal
        # links (e.g. `#{@base_path}/content/123`). Previously we
        # derived this from `handle_params`'s URI arg, but that
        # callback is forbidden on child LiveViews, which now
        # matter because `ArcadeLive` is also rendered inline via
        # `live_render/3` from Qlink pages.
        {QlariusWeb.Layouts, {:set_base_path, "/widgets"}}
      ] do
      live "/arqade", Arcade.ArqadeDiscoveryLive
      live "/arqade/creator/:creator_id", Arcade.ArqadeCreatorLive
      live "/arqade/group/:group_id", Arcade.ArcadeLive
      live "/arqade/catalog/:catalog_id", Arcade.ArcadeCatalogLive
      live "/arqade/:piece_id", Arcade.ArcadeSingleLive
      live "/wallet", WalletLive
      live "/ads_ext/", AdsExtLive
      live "/ads_ext/:split_code", AdsExtLive
      live "/tiqit_pass/:catalog_id", TiqitPassLive
      live "/insta_tip", InstaTipWidgetLive
    end
  end

  scope "/", QlariusWeb do
    pipe_through [:auto_login]

    get "/auto_login/:token", AutoLoginController, :create
  end

  # AuthSheet in-place auth completion endpoint. Uses a bespoke pipeline
  # instead of `:browser` because the client is a JS `fetch()` with
  # `Accept: application/json`, which `plug :accepts, ["html"]` would
  # reject with a 406. The session/CSRF/cookie-host machinery from
  # `:browser` is inlined here; layout and live-flash are skipped since
  # the controller returns 204 (success) or a small JSON error body.
  # See `docs/qlink_auth_refactor_plan.md` §5.9. Also mounted on the
  # qlinkin.bio host scope above (B6) so the AuthSheet's `fetch` can
  # target the same-origin URL on that host.
  pipeline :auth_finalize do
    plug :accepts, ["json"]
    plug :fetch_session
    plug QlariusWeb.Plugs.EnsureSessionSyncId
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  # Bridge "am I signed in?" probe — must stay cheap (no Scope.for_user/1).
  # `protect_from_forgery` is a no-op gate for GET but persists the CSRF
  # token the response hands back for a follow-up mint.
  pipeline :auth_session_probe do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  # Extension SW fan-out logout — no CSRF; vault token is the credential.
  pipeline :auth_extension_remote do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  # Token redemption from widget iframes (finalize token after OTP, vault
  # token from the extension). Browsers that block third-party cookies
  # never send the iframe's session cookie, so there is no session for a
  # CSRF token to match against; the signed, single-use / device-bound
  # token and the per-IP rate limit are the gate. Responses also carry a
  # short-lived widget socket token for when `Set-Cookie` is dropped.
  pipeline :auth_exchange do
    plug :accepts, ["json"]
    plug :fetch_session
    plug QlariusWeb.Plugs.EnsureSessionSyncId
    plug :put_secure_browser_headers
  end

  scope "/auth", QlariusWeb.Auth do
    pipe_through [:auth_finalize]

    post "/extension_token", ExtensionExchangeController, :mint
    post "/invalidate_extension_token", ExtensionExchangeController, :invalidate
  end

  scope "/auth", QlariusWeb.Auth do
    pipe_through [:auth_exchange]

    post "/finalize_session", FinalizeSessionController, :create
    post "/extension_exchange", ExtensionExchangeController, :create
  end

  scope "/auth", QlariusWeb.Auth do
    pipe_through [:auth_session_probe]

    get "/session_status", ExtensionExchangeController, :session_status
  end

  scope "/auth", QlariusWeb.Auth do
    pipe_through [:auth_extension_remote]

    post "/extension_remote_logout", ExtensionExchangeController, :remote_logout
  end

  scope "/auth", QlariusWeb.Auth do
    pipe_through [:browser]

    get "/popup_done", PopupDoneController, :show
    post "/signup_intent/cancel", SignupIntentController, :cancel
  end

  scope "/api", QlariusWeb do
    pipe_through [
      :api,
      :fetch_session,
      :fetch_current_scope_for_user,
      :require_authenticated_api_user
    ]

    get "/push/vapid-public-key", PushController, :vapid_public_key
    post "/push/subscribe", PushController, :subscribe
    post "/push/unsubscribe", PushController, :unsubscribe
    post "/push/track-click", PushController, :track_click

    get "/extension/ad_count", ExtensionController, :ad_count
  end

  scope "/api/admin", QlariusWeb.Api.Admin do
    pipe_through [
      :api,
      :rate_limit_admin_api_reads,
      :fetch_admin_api_scope,
      :require_admin_api_user,
      :put_trait_audit_label,
      :rate_limit_admin_api_writes
    ]

    post "/tokens", TokenController, :create
    delete "/tokens/:id", TokenController, :delete

    get "/agent_guide", AgentGuideController, :show

    get "/creators", CreatorController, :index
    post "/creators", CreatorController, :create
    get "/creators/:id/embeds", CreatorController, :embeds
    get "/creators/:creator_id/recipients", CreatorRecipientController, :index
    post "/creators/:creator_id/recipients", CreatorRecipientController, :create
    get "/creators/:creator_id/recipients/:id", CreatorRecipientController, :show
    patch "/creators/:creator_id/recipients/:id", CreatorRecipientController, :update
    post "/creators/:creator_id/recipients/:id/archive", CreatorRecipientController, :archive
    delete "/creators/:creator_id/recipients/:id", CreatorRecipientController, :delete
    get "/creators/:creator_id/catalogs", CatalogController, :index
    post "/creators/:creator_id/catalogs", CatalogController, :create
    get "/creators/:id", CreatorController, :show
    patch "/creators/:id", CreatorController, :update

    get "/recipients", RecipientController, :index
    post "/recipients", RecipientController, :create
    get "/recipients/:id", RecipientController, :show
    patch "/recipients/:id", RecipientController, :update

    get "/promo_sequences", PromoSequenceController, :index
    post "/promo_sequences", PromoSequenceController, :create
    post "/promo_sequences/:id/slides/reorder", PromoSequenceController, :reorder
    post "/promo_sequences/:id/slides", PromoSequenceController, :add_slide
    patch "/promo_sequences/:id/slides/:slide_id", PromoSequenceController, :update_slide
    delete "/promo_sequences/:id/slides/:slide_id", PromoSequenceController, :delete_slide
    get "/promo_sequences/:id", PromoSequenceController, :show
    patch "/promo_sequences/:id", PromoSequenceController, :update
    delete "/promo_sequences/:id", PromoSequenceController, :delete

    get "/catalogs/:id", CatalogController, :show
    patch "/catalogs/:id", CatalogController, :update
    delete "/catalogs/:id", CatalogController, :delete
    post "/catalogs/:catalog_id/content_groups", ContentGroupController, :create

    get "/content_groups", ContentGroupController, :index
    post "/content_groups/packs", ContentGroupController, :pack
    post "/content_groups/rss_imports", ContentGroupController, :rss_import
    post "/content_groups/youtube_imports", YoutubeImportController, :create
    get "/content_groups/:id", ContentGroupController, :show
    patch "/content_groups/:id", ContentGroupController, :update
    delete "/content_groups/:id", ContentGroupController, :delete
    post "/content_groups/:id/sync", ContentGroupController, :sync
    post "/content_groups/:content_group_id/pieces/reorder", ContentPieceController, :reorder
    get "/content_groups/:content_group_id/pieces", ContentPieceController, :index
    post "/content_groups/:content_group_id/pieces", ContentPieceController, :create

    get "/content_pieces/:id", ContentPieceController, :show
    patch "/content_pieces/:id", ContentPieceController, :update
    post "/content_pieces/:id/archive", ContentPieceController, :archive
    post "/content_pieces/:id/unarchive", ContentPieceController, :unarchive
    delete "/content_pieces/:id", ContentPieceController, :delete

    get "/tiqit_classes", TiqitClassController, :index
    post "/tiqit_classes/bulk", TiqitClassController, :bulk
    post "/tiqit_classes", TiqitClassController, :create
    patch "/tiqit_classes/:id", TiqitClassController, :update
    delete "/tiqit_classes/:id", TiqitClassController, :delete
    get "/youtube/preview", YoutubeImportController, :preview
    get "/rss/preview", ContentGroupController, :rss_preview

    get "/trait_categories", TraitCategoryController, :index
    post "/trait_categories", TraitCategoryController, :create
    patch "/trait_categories/:id", TraitCategoryController, :update
    get "/trait_categories/:trait_category_id/artwork", TraitCategoryArtworkController, :index

    put "/trait_categories/:trait_category_id/artwork/:theme",
        TraitCategoryArtworkController,
        :put

    delete "/trait_categories/:trait_category_id/artwork/:theme",
           TraitCategoryArtworkController,
           :delete

    get "/traits_catalog", TraitController, :catalog
    get "/traits_catalog_with_relationships", TraitController, :catalog_with_relationships
    get "/trait_search", TraitController, :search
    get "/trait_relationships", TraitRelationshipController, :index
    post "/trait_relationships/bulk", TraitRelationshipController, :bulk
    post "/trait_relationships", TraitRelationshipController, :create
    patch "/trait_relationships/:id", TraitRelationshipController, :update
    delete "/trait_relationships/:id", TraitRelationshipController, :delete
    get "/audit_log", AuditLogController, :index
    get "/traits", TraitController, :index
    get "/traits/integrity_report", TraitController, :integrity_report
    patch "/traits/bulk_rules", TraitController, :bulk_rules
    patch "/traits/bulk_search_terms", TraitController, :bulk_search_terms
    post "/traits/design_packs", TraitController, :design_pack
    get "/traits/:id/lookup", TraitController, :lookup
    get "/traits/:id", TraitController, :show
    patch "/traits/:id", TraitController, :update
    post "/traits/:id/children", TraitController, :create_children
    post "/traits/:id/children/:child_id/make_exclusive", TraitController, :make_exclusive
    post "/traits/:id/children/:child_id/unmake_exclusive", TraitController, :unmake_exclusive
    patch "/traits/:id/children/:child_id", TraitController, :update_child
    post "/traits/:id/deactivate", TraitController, :deactivate

    get "/surveys", SurveyController, :index
    post "/surveys", SurveyController, :create
    patch "/surveys/:id", SurveyController, :update
    post "/surveys/:id/questions", SurveyController, :add_question
    delete "/surveys/:id/questions/:question_id", SurveyController, :remove_question
    patch "/survey_questions/:id", SurveyController, :update_question
    patch "/survey_answers/:id", SurveyController, :update_answer

    get "/ad_categories", AdCategoryController, :index
    get "/ad_categories/cohorts", AdCategoryController, :cohorts
    post "/ad_categories", AdCategoryController, :create
    post "/ad_categories/import", AdCategoryController, :import_rows
    post "/ad_categories/cohort", AdCategoryController, :set_cohort
    post "/ad_categories/remap", AdCategoryController, :remap
    post "/ad_categories/prune", AdCategoryController, :prune
    patch "/ad_categories/categories/:category_id", AdCategoryController, :rename_category
    patch "/ad_categories/:row_id", AdCategoryController, :update
    delete "/ad_categories/:row_id", AdCategoryController, :delete

    get "/media_piece_types", MediaPieceTypeController, :index

    get "/media_pieces", MediaPieceController, :index
    post "/media_pieces", MediaPieceController, :create
    get "/media_pieces/:id", MediaPieceController, :show
    patch "/media_pieces/:id", MediaPieceController, :update
    delete "/media_pieces/:id", MediaPieceController, :delete

    get "/marketers", MarketerController, :index
    post "/marketers", MarketerController, :create
    get "/marketers/:id", MarketerController, :show
    patch "/marketers/:id", MarketerController, :update
    delete "/marketers/:id", MarketerController, :delete

    post "/zip_codes/lookup", ZipCodeController, :lookup
    get "/zip_codes", ZipCodeController, :index

    get "/trait_groups", TraitGroupController, :index
    post "/trait_groups", TraitGroupController, :create
    get "/trait_groups/:id", TraitGroupController, :show
    patch "/trait_groups/:id", TraitGroupController, :update
    post "/trait_groups/:id/traits", TraitGroupController, :traits
    delete "/trait_groups/:id", TraitGroupController, :delete

    post "/targets/builds", TargetController, :build
    get "/targets", TargetController, :index
    post "/targets/:id/bands", TargetController, :add_band
    delete "/targets/:id/bands/outermost", TargetController, :delete_outermost
    post "/targets/:id/anti_groups", TargetController, :attach_anti_group
    get "/targets/:id/suggestions", TargetController, :suggestions
    post "/targets/:id/suggestions/dismiss", TargetController, :dismiss_suggestion
    post "/targets/:id/suggestions/reopen", TargetController, :reopen_suggestion
    post "/targets/:id/clone", TargetController, :clone
    post "/targets/:id/populate", TargetController, :populate
    get "/targets/:id/population", TargetController, :population
    get "/targets/:id", TargetController, :show
    patch "/targets/:id", TargetController, :update
    delete "/targets/:id", TargetController, :delete

    get "/media_sequences", MediaSequenceController, :index
    post "/media_sequences", MediaSequenceController, :create
    get "/media_sequences/:id", MediaSequenceController, :show
    delete "/media_sequences/:id", MediaSequenceController, :delete

    post "/campaigns/bid_preview", CampaignController, :bid_preview
    get "/campaigns", CampaignController, :index
    post "/campaigns", CampaignController, :create
    post "/campaigns/:id/launch", CampaignController, :launch
    post "/campaigns/:id/deactivate", CampaignController, :deactivate
    post "/campaigns/:id/reactivate", CampaignController, :reactivate
    get "/campaigns/:id/offers", CampaignController, :offers
    get "/campaigns/:id", CampaignController, :show
    patch "/campaigns/:id", CampaignController, :update
    delete "/campaigns/:id", CampaignController, :delete

    post "/ptp_campaigns/builds", PtpCampaignController, :build
    get "/reports/ptp_coverage", PtpCoverageController, :show

    get "/qai_guides", QaiGuideController, :index
    get "/qai_guides/prompt_preview", QaiGuideController, :prompt_preview
    post "/qai_guides/sync", QaiGuideController, :sync
    post "/qai_guides", QaiGuideController, :create
    get "/qai_guides/:id/revisions", QaiGuideController, :revisions
    get "/qai_guides/:id", QaiGuideController, :show
    patch "/qai_guides/:id", QaiGuideController, :update
    delete "/qai_guides/:id", QaiGuideController, :delete
  end

  # Public images: no session, so browsers and proxies can cache them.
  scope "/", QlariusWeb do
    get "/tag-category-artwork/:category_id/:theme/:version", CategoryArtworkController, :show
  end

  scope "/", QlariusWeb do
    pipe_through [:playback_position]

    post "/playback_positions", PlaybackPositionController, :create
  end

  # Dynamic manifest for PWA - includes referral code in start_url
  scope "/", QlariusWeb do
    pipe_through [:browser]

    get "/app-manifest.webmanifest", ManifestController, :show
  end

  scope "/", QlariusWeb do
    pipe_through [:browser, :iab_detection, :share_fork]

    live_session :public_tiqit_arqade,
      on_mount: [
        {QlariusWeb.UserAuth, :mount_current_scope},
        {QlariusWeb.GetUserIP, :assign_ip},
        {QlariusWeb.InAppBrowserMount, :assign_in_app_browser},
        {QlariusWeb.Layouts, {:set_base_path, "/tiqit"}}
      ] do
      live "/tiqit/arqade", Widgets.Arcade.ArqadeDiscoveryLive
      live "/tiqit/arqade/catalog/:catalog_id", Widgets.Arcade.ArcadeCatalogLive
      live "/tiqit/arqade/creator/:creator_id", Widgets.Arcade.ArqadeCreatorLive
      live "/tiqit/arqade/piece/:piece_id", Widgets.Arcade.ArcadeSingleLive
      live "/tiqit/arqade/:content_group_id", TiqitArqadeLive, :show
      live "/tiqit/arqade/:content_group_id/:content_piece_id", TiqitArqadeLive, :show
      live "/tiqit/gift/:token", TiqitArqadeLive, :gift
      live "/tiqit/share/:token", TiqitArqadeLive, :share
    end
  end

  scope "/webhooks", QlariusWeb.Webhooks do
    pipe_through :api

    post "/qai/:provider", QaiMessagingController, :inbound
    post "/qai/:provider/status", QaiMessagingController, :status
  end

  scope "/qai", QlariusWeb do
    get "/contact.vcf", QaiVCardController, :show
  end

  # Public cookie-free Qai Messages handoff links with 1200x630 Open Graph cards.
  scope "/go", QlariusWeb do
    pipe_through [:public_link_preview]

    get "/trait/:id", QaiLinkController, :trait
    get "/survey/:id", QaiLinkController, :survey
    get "/warnings", QaiLinkController, :warnings
    get "/review", QaiLinkController, :review
    get "/ads", QaiLinkController, :ads
    get "/mefile", QaiLinkController, :mefile
    get "/connectors", QaiLinkController, :connectors
    get "/qai", QaiLinkController, :qai
    get "/wallet", QaiLinkController, :wallet
    get "/notifications", QaiLinkController, :notifications
    get "/referrals", QaiLinkController, :referrals
    get "/home", QaiLinkController, :home
    get "/connect", QaiLinkController, :connect
  end

  scope "/", QlariusWeb do
    pipe_through [:browser]

    # Stamp publisher referral on .app, then bounce to qadabra.co/sponster.
    get "/go/sponster", SponsterInfoRedirectController, :go

    # One-time Qai sign-in handoff requires browser session + CSRF.
    get "/go/signin/:token", QaiLinkController, :signin
    post "/go/signin/:token", QaiLinkController, :confirm_signin

    live_session :hi,
      on_mount: [
        {QlariusWeb.UserAuth, :mount_current_scope}
      ] do
      live "/", HiLive, :index
      live "/hi", HiLive, :index
      live "/text/qai", QaiConnectLive, :index
    end

    live_session :public,
      on_mount: [
        {QlariusWeb.UserAuth, :mount_current_scope},
        {QlariusWeb.UserAuth, :redirect_if_user_is_authenticated}
      ] do
      live "/connect", ConnectLive, :index
      # Proxy-user admin path still uses RegistrationLive (`?mode=proxy`).
      # Public `/register` redirects to `/connect` in RegistrationLive.mount/3.
      live "/register", RegistrationLive, :index
    end

    # Legacy public entry points → unified Connect page.
    get "/login", ConnectRedirectController, :to_connect

    delete "/logout", UserSessionController, :delete
  end

  # Protected routes requiring authentication
  scope "/", QlariusWeb do
    pipe_through [:browser, :require_auth]

    live_session :current_scope,
      on_mount: [
        {QlariusWeb.UserAuth, :mount_current_scope},
        {QlariusWeb.UserAuth, :ensure_authenticated},
        {QlariusWeb.UserAuth, :require_initialized_mefile},
        {QlariusWeb.PWAInstallHooks, :install_banner},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/home", HomeLive, :index
      live "/qlink/support", QlinkSupportLive, :index
      live "/settings", UserSettingsLive, :index
      live "/wallet", WalletLive, :index
      live "/tiqits", TiqitLive, :index

      # Arqade content pages — main app equivalents of /widgets/arqade/...
      # These share the same LiveView modules as the widget versions.
      # @base_path is set at mount to control internal link generation
      # so navigation stays within the correct context (app vs widget).
      # More specific routes must come before the catch-all /arqade/:piece_id.
      live "/content/:id", Widgets.ContentLive
      live "/arqade", Widgets.Arcade.ArqadeDiscoveryLive
      live "/arqade/creator/:creator_id", Widgets.Arcade.ArqadeCreatorLive
      live "/arqade/group/:group_id", Widgets.Arcade.ArcadeLive
      live "/arqade/catalog/:catalog_id", Widgets.Arcade.ArcadeCatalogLive
      live "/arqade/:piece_id", Widgets.Arcade.ArcadeSingleLive
      live "/ads", AdsLive, :index
      live "/referrals", ReferralsLive, :index
      live "/proxy_users", ProxyUsersLive, :index
      live "/me_file", MeFileLive, :index
      live "/me_file/connectors", MeCPConnectorsLive, :index
      live "/me_file_builder", MeFileBuilderLive, :index
      live "/qai", QaiLive, :index

      # Test/Design routes
      live "/test/slide-to-collect", SlideToCollectTestLive, :index

      # Creator dashboard routes
      live "/creators", CreatorDashboard.Index, :index
      live "/creators/new", CreatorDashboard.Index, :new
      live "/creators/link_in_bio_migration", Creators.LinkInBioMigrationLive, :index
      live "/creators/:id", CreatorDashboard.Show, :show
      live "/creators/:id/edit", CreatorDashboard.Show, :edit
      live "/creators/:id/referrals", CreatorDashboard.Referrals, :index
      live "/creators/:creator_id/trait-groups", Creators.TraitGroupsLive, :index
      live "/creators/:creator_id/trait-groups/new", Creators.TraitGroupsLive, :new_trait_group

      live "/creators/:creator_id/trait-groups/:id/topics/:parent_trait_id",
           Creators.TraitGroupsLive,
           :edit_topic

      live "/creators/:creator_id/audiences", Creators.AudiencesLive, :index
      live "/creators/:creator_id/audiences/:id/edit", Creators.AudiencesLive, :edit
      live "/creators/:creator_id/audiences/:id/inspect", Creators.AudiencesLive, :inspect
      live "/creators/:creator_id/audiences/:id", Creators.AudiencesLive, :edit
      live "/creators/:creator_id/insights", Creators.InsightsLive, :index

      # Creator catalog/content routes (migrated from controllers)
      live "/creators/:creator_id/catalogs/new", Creators.CatalogLive.Form, :new
      live "/creators/catalogs/:id", Creators.CatalogLive.Show, :show
      live "/creators/catalogs/:id/edit", Creators.CatalogLive.Form, :edit

      live "/creators/catalogs/:catalog_id/content_groups/new",
           Creators.ContentGroupLive.Form,
           :new

      live "/creators/content_groups/:id", Creators.ContentGroupLive.Show, :show
      live "/creators/content_groups/:id/edit", Creators.ContentGroupLive.Form, :edit
      live "/creators/content_groups/:id/preview", Creators.ContentGroupLive.Preview, :show

      live "/creators/content_groups/:content_group_id/content_pieces/new",
           Creators.ContentPieceLive.Form,
           :new

      live "/creators/content_groups/:content_group_id/youtube_import",
           Creators.ContentGroupLive.YoutubeImport,
           :index

      live "/creators/:creator_id/rss_import", Creators.ContentGroupLive.RssImport, :new

      live "/creators/content_groups/:content_group_id/rss_import",
           Creators.ContentGroupLive.RssImport,
           :into_group

      live "/creators/content_pieces/:id", Creators.ContentPieceLive.Show, :show
      live "/creators/content_pieces/:id/edit", Creators.ContentPieceLive.Form, :edit

      # Qlink Page routes
      live "/creators/:creator_id/qlink_pages/new", Creators.QlinkPageLive.Form, :new
      live "/creators/qlink_pages/:id/edit", Creators.QlinkPageLive.Form, :edit
    end

    # The public Qlink `/@:alias` route now lives in host-scoped blocks
    # above (qlinkin.bio anon + qlink.qadabra.app authed). It was moved
    # out of this `:require_auth` scope so anonymous visitors are no
    # longer redirected to /login when viewing a share URL.

    get "/jump/:id", AdJumpPageController, :jump
    post "/jump/collect", AdJumpPageController, :collect
  end

  scope "/creators_cont", QlariusWeb.Creators do
    pipe_through [:browser, :admin]

    live_session :creators,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/content_pieces/:id", ContentPieceLive.Show, :show
      live "/content_pieces/:id/edit", ContentPieceLive.Form, :edit

      live "/catalogs/:id", CatalogLive.Show, :show
      live "/catalogs/:id/edit", CatalogLive.Form, :edit

      post "/catalogs/:catalog_id/add_default_tiqit_classes",
           CatalogController,
           :add_default_tiqit_classes

      live "/content_groups/:id", ContentGroupLive.Show, :show
      live "/content_groups/:id/edit", ContentGroupLive.Form, :edit
      live "/content_groups/:id/preview", ContentGroupLive.Preview, :show
      live "/content_groups/:content_group_id/content_pieces/new", ContentPieceLive.Form, :new

      post "/content_groups/:content_group_id/add_default_tiqit_classes",
           ContentGroupController,
           :add_default_tiqit_classes

      live "/catalogs/:catalog_id/content_groups/new", ContentGroupLive.Form, :new

      resources "/", CreatorController do
        delete "/delete_image", CreatorController, :delete_image
        live "/catalogs/new", CatalogLive.Form, :new
      end
    end
  end

  # ------ ADMIN ROUTES ------
  # MeCP MCP endpoint: grant-bound bearer token auth, JSON-RPC over HTTP.
  scope "/mecp", QlariusWeb do
    pipe_through :api

    post "/mcp", MeCPController, :rpc
    get "/mcp", MeCPController, :method_not_allowed

    # OAuth 2.1 machine endpoints (no session; PKCE public clients).
    post "/oauth/register", MeCPOAuthController, :register
    post "/oauth/token", MeCPOAuthController, :token
  end

  # OAuth discovery metadata (RFC 9728 + RFC 8414), unauthenticated.
  scope "/.well-known", QlariusWeb do
    pipe_through :api

    get "/oauth-protected-resource", MeCPOAuthController, :protected_resource_metadata
    get "/oauth-protected-resource/mecp/mcp", MeCPOAuthController, :protected_resource_metadata
    get "/oauth-authorization-server", MeCPOAuthController, :authorization_server_metadata
  end

  # OAuth user approval page: browser session required; approving creates the grant.
  scope "/mecp/oauth", QlariusWeb do
    pipe_through [:browser, :require_auth]

    get "/authorize", MeCPOAuthController, :authorize
    post "/authorize", MeCPOAuthController, :approve
  end

  scope "/admin", QlariusWeb.Admin do
    pipe_through [:browser, :admin]

    # Commented out unimplemented DashboardLive module - route not implemented yet
    # live "/", DashboardLive, :index
    get "/traits_index", TraitsIndexController, :index
    get "/mefile_tags_index", MeFileTagsIndexController, :index
    resources "/recipients", RecipientController

    live_session :admin_registration_walkthrough,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/registration_walkthrough", RegistrationWalkthroughLive, :index
    end

    live_session :admin_promo_sequences,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/promo_sequences", PromoSequenceLive, :index
      live "/promo_sequences/new", PromoSequenceLive, :new
      live "/promo_sequences/:id", PromoSequenceLive, :edit
    end

    live_session :admin_proxy_users,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/proxy_users", ProxyUsersLive, :index
      live "/proxy_users/:id", ProxyUsersLive, :edit
    end

    live_session :admin_recipients,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/recipients/:id/referrals", RecipientReferralsLive, :index
    end

    live_session :admin_marketers,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/campaigns", UnlaunchedCampaignsLive, :index
      live "/marketers", MarketerManagerLive, :index
      live "/marketers/new", MarketerManagerLive, :new
      live "/marketers/:id", MarketerManagerLive, :show
      live "/marketers/:id/edit", MarketerManagerLive, :edit
    end

    live_session :admin_trait_categories,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/trait_categories", TraitCategoryManagerLive, :index
      live "/trait_categories/new", TraitCategoryManagerLive, :new
      live "/trait_categories/:id/edit", TraitCategoryManagerLive, :edit
    end

    live_session :admin_ad_categories,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/ad_categories", AdCategoryManagerLive, :index
      live "/ad_categories/new", AdCategoryManagerLive, :new
      live "/ad_categories/:id/edit", AdCategoryManagerLive, :edit
    end

    live_session :admin_survey_categories,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/survey_categories", SurveyCategoryManagerLive, :index
      live "/survey_categories/new", SurveyCategoryManagerLive, :new
      live "/survey_categories/:id/edit", SurveyCategoryManagerLive, :edit
    end

    live_session :admin_traits,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/traits", TraitManagerLive, :index
    end

    live_session :admin_surveys,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/surveys", SurveyManagerLive, :index
    end

    live_session :admin_alias_words,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/alias_words", AliasWordsLive, :index
    end

    live_session :admin_global_variables,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/global_variables", GlobalVariablesLive, :index
    end

    live_session :admin_mefile_inspector,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/mefile_inspector", MeFileInspectorLive, :index
      live "/mefile_inspector/:id", MeFileInspectorLive.Show, :show
    end

    live_session :admin_sponster_ledger,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/sponster_ledger", SponsterLedgerLive, :index
    end

    live_session :admin_widget_serves,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/widget_serves", WidgetServesLive, :index
    end

    live_session :admin_mecp_access_log,
      on_mount: [
        {QlariusWeb.UserAuth, :ensure_admin},
        {QlariusWeb.Layouts, :set_current_path}
      ] do
      live "/mecp_access_log", MeCPAccessLogLive, :index
      live "/qai_economics", QaiEconomicsLive, :index
      live "/qai_oracle", QaiOracleLive, :index
      live "/qai_guides", QaiGuidesLive, :index
    end
  end
end
