defmodule QlariusWeb.HomeNudgesLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Qai.Messaging
  alias Qlarius.Repo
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

  test "tapping the Qai nudge opens the Message Qai popover and dismissing closes it", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/home")
    render_async(view)

    refute has_element?(view, "#home-qai-connect-modal")

    view |> element("#home-nudges-connect_qai_messaging .nudge-card__open") |> render_click()

    assert has_element?(view, "#home-qai-connect-modal", "Message Qai")
    assert has_element?(view, "#home-qai-connect-open-messages")

    view |> element("#home-qai-connect-modal button", "Later") |> render_click()

    refute has_element?(view, "#home-qai-connect-modal")
    assert has_element?(view, "#home-nudges-invite")
  end

  test "followup Qai nudge opens as a dismissable Message Qai popover instead of an inline card",
       %{conn: conn} do
    previous = Application.get_env(:qlarius, :task_first_followup)
    Application.put_env(:qlarius, :task_first_followup, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :task_first_followup),
        else: Application.put_env(:qlarius, :task_first_followup, previous)
    end)

    {:ok, view, _html} = live(conn, ~p"/home")
    html = render_async(view)

    assert has_element?(view, "#home-qai-connect-modal", "Message Qai")

    assert has_element?(view, "#home-nudges-connect_qai_messaging", "Connect with Qai")
    assert html =~ ~s(src="/images/nudges/qai.svg")

    assert has_element?(view, "#home-nudges-tag_goal", "Reach 25 tags")
    refute html =~ "Power your AI"
    refute html =~ "home-product--qai"

    view |> element("#home-qai-connect-modal button", "Later") |> render_click()
    refute has_element?(view, "#home-qai-connect-modal")
    assert has_element?(view, "#home-nudges-connect_qai_messaging")
    assert has_element?(view, "#home-nudges-tag_goal")

    {:ok, reloaded, _html} = live(conn, ~p"/home")
    render_async(reloaded)
    refute has_element?(reloaded, "#home-qai-connect-modal")
    assert has_element?(reloaded, "#home-nudges-connect_qai_messaging")
    assert has_element?(reloaded, "#home-nudges-tag_goal")
  end

  test "open Message Qai popover flips live to connected on PubSub update", %{
    conn: conn,
    user: user
  } do
    previous = Application.get_env(:qlarius, :task_first_followup)
    Application.put_env(:qlarius, :task_first_followup, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :task_first_followup),
        else: Application.put_env(:qlarius, :task_first_followup, previous)
    end)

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

    view |> element("#home-qai-connect-modal button", "Continue to Qadabra") |> render_click()
    refute has_element?(view, "#home-qai-connect-modal")
  end
end
