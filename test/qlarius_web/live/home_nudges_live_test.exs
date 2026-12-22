defmodule QlariusWeb.HomeNudgesLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures
  import Qlarius.TargetingFixtures

  alias Qlarius.Accounts
  alias Qlarius.Qai.Messaging
  alias Qlarius.Repo
  alias Qlarius.Sponster.NewSponsorships
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.TagRecommendations
  alias Qlarius.YouData.TagRecommendations.{History, Pause}
  alias Qlarius.YouData.Traits.Trait

  setup %{conn: conn} do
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
    trait.(%{id: 3, parent_trait_id: 1, trait_name: "Male"})
    trait.(%{id: 200_093, parent_trait_id: 93, trait_name: "25-34"})

    Qlarius.System.set_global_variable("STRONG_START_TAG_GOAL", "25")

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "nudge-lv-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        sex_trait_id: 3,
        age_trait_id: 200_093
      })

    %{conn: log_in_user(conn, user), user: user}
  end

  test "next steps show under the overview as small cards", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/home")
    html = render_async(view)

    assert has_element?(view, "#home-nudges-tag_goal", "Reach 25 tags")
    assert has_element?(view, "#home-nudges-invite", "Invite friends")
    assert html =~ ~s(src="/images/nudges/tag_goal.svg")
    refute html =~ "Finish setting up"
  end

  test "tag nudges stay away while tagging is paused", %{conn: conn, user: user} do
    me_file = Repo.preload(user, :me_file).me_file
    {:ok, _until} = Pause.pause_for_local_day(me_file.id, user)

    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)

    refute has_element?(view, "#home-nudges-tag_goal")
    assert has_element?(view, "#home-nudges-invite")
  end

  test "new sponsorships are announced once, until Ads opens", %{conn: conn, user: user} do
    me_file = Repo.preload(user, :me_file).me_file
    NewSponsorships.mark_seen(me_file.id, DateTime.add(DateTime.utc_now(), -1, :day))

    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)
    refute has_element?(view, "#home-new-sponsorships")

    owner = %{marketer_id: marketer_fixture().id}
    group = trait_group_fixture(owner, [trait_fixture(parent_trait_fixture())])
    offer_fixture(me_file, live_campaign_fixture(target_fixture(owner, [[group]])))

    Repo.update_all(MeFileTag,
      set: [modified_date: NaiveDateTime.add(NaiveDateTime.utc_now(:second), -2, :hour)]
    )

    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)
    assert has_element?(view, "#home-new-sponsorships", "New sponsorships are available")
    refute view |> element("#home-new-sponsorships") |> render() =~ "$"

    {:ok, ads, _html} = live(conn, ~p"/ads")
    render(ads)

    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)
    refute has_element?(view, "#home-new-sponsorships")
  end

  describe "one suggested tag" do
    setup do
      topic =
        insert_category!("Getting around")
        |> insert_trait!("Commute")
        |> Ecto.Changeset.change(
          input_type: "single_select",
          builder_headline: "How do you usually get around?"
        )
        |> Repo.update!()
        |> survey_trait!()

      insert_trait!(nil, "Bus", parent_trait_id: topic.id)
      %{topic: topic}
    end

    test "is off until it is switched on", %{conn: conn} do
      for path <- [~p"/home", ~p"/ads"] do
        {:ok, view, _html} = live(conn, path)
        render_async(view)
        refute render(view) =~ "How do you usually get around?"
      end
    end

    test "shows on an empty Ads page, and Maybe later puts it off everywhere",
         %{conn: conn, user: user, topic: topic} do
      Qlarius.System.set_global_variable("MEFILE_SUGGESTIONS_CONTEXTUAL", "on")
      me_file = Repo.preload(user, :me_file).me_file

      {:ok, ads, _html} = live(conn, ~p"/ads")
      assert has_element?(ads, "#ads-tag-suggestion", "How do you usually get around?")
      assert History.by_trait(me_file.id)[topic.id].last_channel == "ads"

      ads |> element("#ads-tag-suggestion button", "Maybe later") |> render_click()
      refute has_element?(ads, "#ads-tag-suggestion")
      assert History.by_trait(me_file.id)[topic.id].snooze_count == 1
      assert TagRecommendations.contextual(me_file.id, "home") == nil
    end

    test "opens the tag from Home, and rests while tagging is paused",
         %{conn: conn, user: user, topic: topic} do
      Qlarius.System.set_global_variable("MEFILE_SUGGESTIONS_CONTEXTUAL", "on")
      me_file = Repo.preload(user, :me_file).me_file

      {:ok, view, _html} = live(conn, ~p"/home")
      render_async(view)

      assert {:error, {:live_redirect, %{to: to}}} =
               view |> element("#home-tag-suggestion a", "Add a tag") |> render_click()

      assert to =~ to_string(topic.id) or to =~ "Commute"

      {:ok, _until} = Pause.pause_for_local_day(me_file.id, user)
      {:ok, view, _html} = live(conn, ~p"/home")
      render_async(view)
      refute has_element?(view, "#home-tag-suggestion")
    end
  end

  test "tapping a card opens its page", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)

    assert {:error, {:live_redirect, %{to: "/referrals"}}} =
             view
             |> element("#home-nudges-invite .nudge-card__open")
             |> render_click()
  end

  test "a dismissed card stays gone after reload", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)

    view |> element("#home-nudges-notifications .nudge-card__dismiss") |> render_click()
    refute has_element?(view, "#home-nudges-notifications")

    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)

    refute has_element?(view, "#home-nudges-notifications")
    assert has_element?(view, "#home-nudges-invite")
  end

  test "unconnected user sees the Message Qai popover automatically regardless of followup flag, dismisses it for 24h, and keeps the persistent Qai nudge card",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/home")
    html = render_async(view)

    assert has_element?(view, "#home-qai-connect-modal", "Message Qai")
    assert has_element?(view, "#home-qai-connect-open-messages")
    assert has_element?(view, "#home-nudges-connect_qai_messaging", "Connect with Qai")
    refute has_element?(view, "#home-nudges-connect_qai_messaging .nudge-card__dismiss")
    assert html =~ ~s(src="/images/nudges/qai.svg")
    assert has_element?(view, "#home-nudges-tag_goal", "Reach 25 tags")
    refute html =~ "Power your AI"
    refute html =~ "home-product--qai"

    view |> element("#home-qai-connect-modal button", "Later") |> render_click()
    refute has_element?(view, "#home-qai-connect-modal")
    assert has_element?(view, "#home-nudges-connect_qai_messaging")
    assert has_element?(view, "#home-nudges-tag_goal")

    # Reload stays dismissed for 24h, while the in-page Qai nudge remains and can reopen it.
    {:ok, reloaded, _html} = live(conn, ~p"/home")
    render_async(reloaded)
    refute has_element?(reloaded, "#home-qai-connect-modal")
    assert has_element?(reloaded, "#home-nudges-connect_qai_messaging")

    reloaded
    |> element("#home-nudges-connect_qai_messaging .nudge-card__open")
    |> render_click()

    assert has_element?(reloaded, "#home-qai-connect-modal", "Message Qai")
  end

  test "open Message Qai popover flips live to connected on PubSub update", %{
    conn: conn,
    user: user
  } do
    me_file = Repo.preload(user, :me_file).me_file

    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)

    assert has_element?(view, "#home-qai-connect-modal", "Message Qai")

    {:ok, connection} =
      Messaging.upsert_connection(me_file.id, %{
        status: "active",
        connected_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    Messaging.broadcast_connection_updated(connection)

    assert has_element?(view, "#home-qai-connect-modal", "We're connected")
    refute has_element?(view, "#home-nudges-connect_qai_messaging")

    view |> element("#home-qai-connect-modal button", "Continue to Qadabra") |> render_click()
    refute has_element?(view, "#home-qai-connect-modal")
  end
end
