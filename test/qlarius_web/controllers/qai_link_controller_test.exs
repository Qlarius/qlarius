defmodule QlariusWeb.QaiLinkControllerTest do
  use QlariusWeb.ConnCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.Accounts.UserToken
  alias Qlarius.Repo
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.Traits.{Trait, TraitCategory}
  alias QlariusWeb.UserAuth

  @imessage_ua "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) Version/9.0.1 Safari/601.2.4 facebookexternalhit/1.1 Facebot Twitterbot/1.0"
  @browser_ua "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

  setup do
    cat =
      Repo.insert!(%TraitCategory{
        name: "Eating & Drinking",
        display_order: 1,
        added_by: 1,
        modified_by: 1
      })

    trait =
      Repo.insert!(%Trait{
        trait_name: "Meats Preferences",
        trait_category_id: cat.id,
        input_type: "multi_select",
        is_active: true,
        display_order: 1,
        added_by: 1,
        modified_by: 1
      })

    survey =
      Repo.insert!(%Survey{
        name: "Strong Start Essentials",
        display_order: 1,
        active: true,
        created_by: 1,
        updated_by: 1
      })

    %{trait: trait, survey: survey}
  end

  defp assert_public_og_handoff(conn, expected_target, expected_title, expected_image) do
    body = html_response(conn, 200)

    assert get_resp_header(conn, "cache-control") == ["public, max-age=300"]
    assert get_resp_header(conn, "set-cookie") == []

    assert body =~ ~s(property="og:title" content="#{expected_title}")
    assert body =~ ~s(property="og:image:type" content="image/png")
    assert body =~ ~s(property="og:image:width" content="1200")
    assert body =~ ~s(property="og:image:height" content="630")
    assert body =~ ~s(name="twitter:card" content="summary_large_image")
    assert body =~ expected_image
    assert body =~ ~s[window.location.replace(#{Jason.encode!(expected_target)})]
    assert body =~ ~s(href="#{expected_target}")
    refute body =~ "http-equiv=\"refresh\""
  end

  describe "GET /go/trait/:id" do
    test "sensitive topic previews keep the Builder destination without naming the topic",
         %{trait: trait} do
      for score <- [1, 2] do
        Repo.update!(Ecto.Changeset.change(trait, sensitivity_score: score))

        conn =
          build_conn()
          |> put_req_header("user-agent", @imessage_ua)
          |> get(~p"/go/trait/#{trait.id}")

        refute html_response(conn, 200) =~ trait.trait_name

        assert_public_og_handoff(
          conn,
          "/me_file_builder?trait_id=#{trait.id}",
          "MeFile Builder — Qadabra",
          "/images/og/mefile.png"
        )
      end
    end

    test "serves cookie-free 200 OG card with instant JS redirect for both Safari and crawler UAs",
         %{trait: trait} do
      for ua <- [@browser_ua, @imessage_ua] do
        conn =
          build_conn()
          |> put_req_header("user-agent", ua)
          |> get(~p"/go/trait/#{trait.id}")

        assert_public_og_handoff(
          conn,
          "/me_file_builder?trait_id=#{trait.id}",
          "Meats Preferences — MeFile Builder",
          "/images/og/mefile.png"
        )
      end
    end
  end

  describe "GET /go/survey/:id" do
    test "serves cookie-free 200 OG card with instant JS redirect for both Safari and crawler UAs",
         %{survey: survey} do
      for ua <- [@browser_ua, @imessage_ua] do
        conn =
          build_conn()
          |> put_req_header("user-agent", ua)
          |> get(~p"/go/survey/#{survey.id}")

        assert_public_og_handoff(
          conn,
          "/me_file_builder?survey_id=#{survey.id}",
          "Strong Start Essentials — MeFile Builder",
          "/images/og/mefile.png"
        )
      end
    end
  end

  describe "static /go/* shortcuts" do
    test "serves cookie-free 200 OG cards with mapped 1200x630 images and JS redirect for all shortcuts" do
      for {path, expected_target, expected_title, expected_image} <- [
            {"/go/warnings", "/me_file?status=red", "Review MeFile Warnings — Qadabra",
             "/images/og/mefile.png"},
            {"/go/review", "/me_file?status=yellow", "Review MeFile Tags — Qadabra",
             "/images/og/mefile.png"},
            {"/go/ads", "/ads", "Live Sponster Ads — Qadabra", "/images/og/ads.png"},
            {"/go/mefile", "/me_file_builder", "MeFile Builder — Qadabra",
             "/images/og/mefile.png"},
            {"/go/connectors", "/me_file/connectors", "Connect Your AI (MeCP) — Qadabra",
             "/images/og/connectors.png"},
            {"/go/qai", "/qai", "Chat with Qai — Qadabra", "/images/og/brand-qai.png"},
            {"/go/wallet", "/wallet", "My Wallet — Qadabra", "/images/og/wallet.png"},
            {"/go/notifications", "/settings?setting=notifications", "Notifications — Qadabra",
             "/images/og/default.png"},
            {"/go/referrals", "/referrals", "Referrals — Qadabra",
             "/images/og/brand-qadabra-crowd.png"},
            {"/go/home", "/home", "Qadabra", "/images/og/default.png"},
            {"/go/connect", "/connect?return_to=/text/qai", "Sign in or Create Account — Qadabra",
             "/images/og/connect.png"}
          ],
          ua <- [@browser_ua, @imessage_ua] do
        conn = build_conn() |> put_req_header("user-agent", ua) |> get(path)
        assert_public_og_handoff(conn, expected_target, expected_title, expected_image)
      end
    end
  end

  describe "GET & POST /go/signin/:token (on-demand zero-OTP Qai sign-in)" do
    defp create_signin_user! do
      sex_parent =
        Repo.get(Trait, 1) ||
          Repo.insert!(%Trait{
            id: 1,
            trait_name: "Sex",
            input_type: "text",
            display_order: 1,
            modified_by: 0,
            added_by: 0
          })

      age_parent =
        Repo.get(Trait, 93) ||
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
          parent_trait_id: sex_parent.id,
          trait_name: "Male",
          input_type: "text",
          display_order: 1,
          modified_by: 0,
          added_by: 0
        })

      age =
        Repo.insert!(%Trait{
          parent_trait_id: age_parent.id,
          trait_name: "35",
          input_type: "text",
          display_order: 1,
          modified_by: 0,
          added_by: 0
        })

      {:ok, %{user: user}} =
        Accounts.register_new_user(%{
          alias: "signin-link-#{System.unique_integer([:positive])}",
          date_of_birth: ~D[1990-01-01],
          mobile_number: "+1555010#{Enum.random(1000..9999)}",
          sex_trait_id: male.id,
          age_trait_id: age.id
        })

      user
    end

    test "link preview crawlers get destination OG card and do NOT consume the token", %{
      conn: conn
    } do
      user = create_signin_user!()
      token = Accounts.generate_qai_signin_token(user, "/ads")

      bot_conn =
        conn
        |> put_req_header("user-agent", @imessage_ua)
        |> get(~p"/go/signin/#{token}")

      body = html_response(bot_conn, 200)
      assert body =~ ~s(property="og:title" content="Live Sponster Ads — Qadabra")
      assert body =~ "/images/og/ads.png"
      assert body =~ ~s(property="og:image:width" content="1200")
      assert body =~ ~s(name="twitter:card" content="summary_large_image")
      refute body =~ user.alias
      assert get_resp_header(bot_conn, "cache-control") == ["no-store, private"]
      assert get_resp_header(bot_conn, "referrer-policy") == ["no-referrer"]

      # Token is still valid after bot preview
      assert {:ok, %{user_id: user_id, return_to: "/ads"}} = Accounts.peek_qai_signin_token(token)
      assert user_id == user.id
    end

    test "link preview crawlers show wallet OG card and do NOT consume the token", %{conn: conn} do
      user = create_signin_user!()
      token = Accounts.generate_qai_signin_token(user, "/wallet")

      bot_conn =
        conn
        |> put_req_header("user-agent", @imessage_ua)
        |> get(~p"/go/signin/#{token}")

      body = html_response(bot_conn, 200)
      assert body =~ ~s(property="og:title" content="My Wallet — Qadabra")
      assert body =~ "/images/og/wallet.png"
      assert get_resp_header(bot_conn, "cache-control") == ["no-store, private"]
      assert get_resp_header(bot_conn, "referrer-policy") == ["no-referrer"]

      assert {:ok, %{user_id: user_id, return_to: "/wallet"}} =
               Accounts.peek_qai_signin_token(token)

      assert user_id == user.id
    end

    test "invalid tokens keep the generic connect OG card for link previews", %{conn: conn} do
      bot_conn =
        conn
        |> put_req_header("user-agent", @imessage_ua)
        |> get(~p"/go/signin/not-a-real-token")

      body = html_response(bot_conn, 200)
      assert body =~ ~s(property="og:title" content="Sign in to Qadabra")
      assert body =~ "/images/og/connect.png"
      assert get_resp_header(bot_conn, "cache-control") == ["no-store, private"]
      assert get_resp_header(bot_conn, "referrer-policy") == ["no-referrer"]
    end

    test "GET renders POST confirmation page with OG card without consuming; POST signs in with remember_me, redirects to destination, and burns token",
         %{conn: conn} do
      user = create_signin_user!()
      token = Accounts.generate_qai_signin_token(user, "/ads")

      # GET renders confirmation button + OG card (for Safari LinkPresentation) and does not burn token or sign in
      get_conn =
        conn
        |> put_req_header("user-agent", @browser_ua)
        |> get(~p"/go/signin/#{token}")

      html = html_response(get_conn, 200)
      assert html =~ "Sign in to Qadabra"
      assert html =~ ~s(property="og:title" content="Live Sponster Ads — Qadabra")
      assert html =~ "/images/og/ads.png"
      assert html =~ ~s(name="twitter:card" content="summary_large_image")
      assert html =~ "Continue to Sponster Ads"
      assert html =~ ~s(method="post")
      assert html =~ ~s(action="/go/signin/#{token}")
      refute html =~ user.alias
      assert is_nil(get_session(get_conn, :user_token))
      assert {:ok, _} = Accounts.peek_qai_signin_token(token)

      # POST confirms, creates remember_me cookie, redirects to /ads
      post_conn =
        build_conn()
        |> put_req_header("user-agent", @browser_ua)
        |> post(~p"/go/signin/#{token}")

      assert redirected_to(post_conn, 302) == "/ads"
      assert is_binary(get_session(post_conn, :user_token))
      assert Map.has_key?(post_conn.resp_cookies, UserAuth.remember_me_cookie())
      assert post_conn.resp_cookies[UserAuth.remember_me_cookie()].max_age == 60 * 60 * 24 * 60

      # Token is single-use: second POST or GET fails
      assert :error == Accounts.peek_qai_signin_token(token)

      replay_conn =
        build_conn()
        |> put_req_header("user-agent", @browser_ua)
        |> post(~p"/go/signin/#{token}")

      assert redirected_to(replay_conn, 302) == "/connect"
      assert Phoenix.Flash.get(replay_conn.assigns.flash, :error) =~ "expired or was already used"
    end

    test "expired tokens show expired page on GET, fail on POST, and are pruned by prune_expired_qai_signin_tokens",
         %{conn: conn} do
      import Ecto.Query

      user = create_signin_user!()
      token = Accounts.generate_qai_signin_token(user, "/me_file_builder")

      old_ts = DateTime.add(DateTime.utc_now(), -15, :minute) |> DateTime.truncate(:second)

      from(t in UserToken, where: t.user_id == ^user.id and t.context == "qai_signin")
      |> Repo.update_all(set: [inserted_at: old_ts])

      get_conn =
        conn
        |> put_req_header("user-agent", @browser_ua)
        |> get(~p"/go/signin/#{token}")

      html = html_response(get_conn, 200)
      assert html =~ "Sign-in link expired"
      assert html =~ "/images/og/connect.png"
      assert html =~ ~s(href="/connect")

      post_conn =
        build_conn()
        |> put_req_header("user-agent", @browser_ua)
        |> post(~p"/go/signin/#{token}")

      assert redirected_to(post_conn, 302) == "/connect"

      assert Accounts.prune_expired_qai_signin_tokens() >= 1
    end

    test "GET redirects directly to return_to when browser is already signed in as the same user",
         %{conn: conn} do
      user = create_signin_user!()
      token = Accounts.generate_qai_signin_token(user, "/me_file_builder?trait_id=42")

      authed_conn =
        conn
        |> log_in_user(user)
        |> put_req_header("user-agent", @browser_ua)
        |> get(~p"/go/signin/#{token}")

      assert redirected_to(authed_conn, 302) == "/me_file_builder?trait_id=42"
    end
  end
end
