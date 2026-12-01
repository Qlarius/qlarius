defmodule QlariusWeb.QaiLinkControllerTest do
  use QlariusWeb.ConnCase, async: true

  alias Qlarius.Repo
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.Traits.{Trait, TraitCategory}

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

  describe "GET /go/trait/:id" do
    test "redirects real browsers straight to MeFile Builder with trait_id", %{
      conn: conn,
      trait: trait
    } do
      conn =
        conn
        |> put_req_header("user-agent", @browser_ua)
        |> get(~p"/go/trait/#{trait.id}")

      assert redirected_to(conn, 302) == "/me_file_builder?trait_id=#{trait.id}"
    end

    test "returns Open Graph preview HTML for Apple Messages link crawler", %{
      conn: conn,
      trait: trait
    } do
      conn =
        conn
        |> put_req_header("user-agent", @imessage_ua)
        |> get(~p"/go/trait/#{trait.id}")

      body = html_response(conn, 200)
      assert body =~ ~s(property="og:title" content="Meats Preferences — MeFile Builder")
      assert body =~ ~s(property="og:image")
      assert body =~ "/images/qadabra_app_icon_512.png"
    end
  end

  describe "GET /go/survey/:id" do
    test "redirects browsers to survey_id and returns OG card for link previews", %{
      conn: conn,
      survey: survey
    } do
      browser_conn =
        conn
        |> put_req_header("user-agent", @browser_ua)
        |> get(~p"/go/survey/#{survey.id}")

      assert redirected_to(browser_conn, 302) == "/me_file_builder?survey_id=#{survey.id}"

      bot_conn =
        build_conn()
        |> put_req_header("user-agent", @imessage_ua)
        |> get(~p"/go/survey/#{survey.id}")

      body = html_response(bot_conn, 200)
      assert body =~ ~s(property="og:title" content="Strong Start Essentials — MeFile Builder")
    end
  end

  describe "static /go/* shortcuts" do
    test "redirects browsers and serves OG cards for warnings, review, ads, and mefile", %{
      conn: conn
    } do
      for {path, expected_redirect, expected_title} <- [
            {"/go/warnings", "/me_file?status=red", "Review MeFile Warnings — Qadabra"},
            {"/go/review", "/me_file?status=yellow", "Review MeFile Tags — Qadabra"},
            {"/go/ads", "/ads", "Live Sponster Ads — Qadabra"},
            {"/go/mefile", "/me_file_builder", "MeFile Builder — Qadabra"},
            {"/go/connectors", "/me_file/connectors", "Connect Your AI (MeCP) — Qadabra"},
            {"/go/qai", "/qai", "Chat with Qai — Qadabra"}
          ] do
        r_conn = conn |> put_req_header("user-agent", @browser_ua) |> get(path)
        assert redirected_to(r_conn, 302) == expected_redirect

        b_conn = build_conn() |> put_req_header("user-agent", @imessage_ua) |> get(path)
        assert html_response(b_conn, 200) =~ ~s(property="og:title" content="#{expected_title}")
      end
    end
  end
end
