defmodule QlariusWeb.HomeContentWelcomeTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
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
    trait.(%{id: 200_001, parent_trait_id: 1, trait_name: "Male"})
    trait.(%{id: 200_093, parent_trait_id: 93, trait_name: "25-34"})

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "home-welcome-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+1555010#{:rand.uniform(8999) + 1000}",
        sex_trait_id: 200_001,
        age_trait_id: 200_093
      })

    %{conn: log_in_user(conn, user), user: user}
  end

  test "content next emphasizes return to origin", %{conn: conn} do
    {:ok, _view, html} =
      live(conn, ~p"/home?from=content_welcome&next=content&return_to=/tiqit/arqade/29")

    assert html =~ "jump back to your content"
    assert html =~ ~s(href="/tiqit/arqade/29")
    assert html =~ "Or finish setup later"
    refute html =~ "Meet Qai"
  end

  test "setup next introduces Qai in-app with a safe content return", %{conn: conn} do
    {:ok, _view, html} =
      live(conn, ~p"/home?from=content_welcome&next=setup&return_to=/tiqit/arqade/29")

    assert html =~ "set up your Qadabra account"
    assert html =~ "Meet Qai"
    assert html =~ ~s(href="/tiqit/arqade/29")
    assert html =~ "Continue setup"
  end

  test "unsafe return_to is dropped from the banner", %{conn: conn} do
    {:ok, _view, html} =
      live(
        conn,
        ~p"/home?from=content_welcome&next=content&return_to=#{URI.encode_www_form("https://evil.example")}"
      )

    assert html =~ "jump back to your content"
    refute html =~ "evil.example"
  end
end
