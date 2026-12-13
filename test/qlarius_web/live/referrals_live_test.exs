defmodule QlariusWeb.ReferralsLiveTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Referrals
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
        alias: "refs-lv-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        sex_trait_id: 200_001,
        age_trait_id: 200_093
      })

    %{conn: log_in_user(conn, user), user: user}
  end

  test "a new member sees the summary, their link and code, and the referrer form", %{
    conn: conn
  } do
    {:ok, _view, html} = live(conn, ~p"/referrals")

    assert html =~ "wallet-summary__hero"
    assert html =~ "paid from 0 referrals"
    assert html =~ "Your link"
    assert html =~ ~s(id="referral-link-input")
    assert html =~ ~s(id="referral-code-text")
    assert html =~ "Did someone refer you?"
    assert html =~ "10 days left to add a referrer."
    assert html =~ ~s(phx-submit="save_referral_code")

    # Nothing pending, nobody referred yet, so one column
    refute html =~ "referral-pending"
    refute html =~ "People you referred"
    refute html =~ "referrals-board--split"
    refute html =~ "Earnings"
  end

  test "an unknown referral code shows an error under the field", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/referrals")

    html = view |> form("form[phx-submit='save_referral_code']", code: "nope") |> render_submit()

    assert html =~ "Invalid referral code"
  end

  test "the referral list shows only the masked alias of the person referred", %{
    conn: conn,
    user: user
  } do
    {:ok, %{me_file: referred}} =
      Accounts.register_new_user(%{alias: "Bluebird-5678", date_of_birth: ~D[1990-01-01]})

    referrer = Accounts.get_me_file_by_user_id(user.id)
    assert {:ok, _} = Referrals.create_referral("mefile", referrer.id, referred.id)
    assert [row] = Referrals.list_referrals_for_referrer("mefile", referrer.id)
    assert row.alias == "Bl••••••-5678"
    refute Ecto.assoc_loaded?(row.referral.referred_me_file)

    {:ok, _view, html} = live(conn, ~p"/referrals")
    assert html =~ "Bl••••••-5678"
    refute html =~ "Bluebird-5678"
  end

  test "saving a valid code shows the masked referrer alias and closes the form", %{conn: conn} do
    {:ok, %{user: referrer}} =
      Accounts.register_new_user(%{
        alias: "Orchid-1234",
        date_of_birth: ~D[1990-01-01],
        sex_trait_id: 200_001,
        age_trait_id: 200_093
      })

    referrer_me_file = Accounts.get_me_file_by_user_id(referrer.id)

    {:ok, referrer_me_file} =
      Referrals.set_referral_code(referrer_me_file, "m-referrer1234")

    {:ok, view, html} = live(conn, ~p"/referrals")
    assert html =~ "Did someone refer you?"

    html =
      view
      |> form("form[phx-submit='save_referral_code']", code: referrer_me_file.referral_code)
      |> render_submit()

    assert html =~ "Referred by"
    assert html =~ "Or••••-1234"
    refute html =~ "Orchid-1234"
    refute html =~ "Referred by Mefile"
    refute html =~ ~s(phx-submit="save_referral_code")
  end

  test "hides the referrer section once the 10 days have passed", %{conn: conn, user: user} do
    past =
      DateTime.utc_now()
      |> DateTime.add(-11, :day)
      |> DateTime.to_naive()
      |> NaiveDateTime.truncate(:second)

    user |> Ecto.Changeset.change(%{inserted_at: past}) |> Repo.update!()

    {:ok, _view, html} = live(conn, ~p"/referrals")

    assert html =~ "Your link"
    refute html =~ "Your referrer"
    refute html =~ "The 10 days to add a referrer have passed."
    refute html =~ ~s(phx-submit="save_referral_code")
  end
end
