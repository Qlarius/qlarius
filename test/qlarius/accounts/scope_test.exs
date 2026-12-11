defmodule Qlarius.Accounts.ScopeTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Accounts
  alias Qlarius.Accounts.Scope
  alias Qlarius.Repo
  alias Qlarius.Wallets.LedgerHeader

  test "for_user reloads a ledger header already sitting on the session user" do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "scope-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    user = Repo.preload(user, me_file: :ledger_header)
    before = Scope.for_user(user)

    header = Repo.get_by!(LedgerHeader, me_file_id: user.me_file.id)

    header
    |> Ecto.Changeset.change(%{balance: Decimal.add(header.balance, Decimal.new("1.50"))})
    |> Repo.update!()

    after_collect = Scope.for_user(user)

    assert Decimal.equal?(
             after_collect.wallet_balance,
             Decimal.add(before.wallet_balance, Decimal.new("1.50"))
           )
  end

  test "for_user handles a user without a MeFile" do
    user =
      %Qlarius.Accounts.User{}
      |> Qlarius.Accounts.User.registration_changeset(%{
        alias: "no-mefile-#{System.unique_integer([:positive])}"
      })
      |> Repo.insert!()

    scope = Scope.for_user(user)

    assert scope.true_user.id == user.id
    assert scope.user.id == user.id
    assert scope.user.me_file == nil
    assert scope.home_zip == "NO ZIP"
    assert scope.ads_count == 0
    assert scope.three_tap_ad_count == 0
    assert scope.video_ad_count == 0
    assert scope.trait_count == 0
    assert scope.tag_count == 0
    assert Decimal.equal?(scope.wallet_balance, Decimal.new("0.00"))
    assert Decimal.equal?(scope.available_to_tip, Decimal.new("0.00"))
    assert Decimal.equal?(scope.offered_amount, Decimal.new("0.00"))
    assert scope.pending_referral_clicks_count == 0
    assert scope.active_tiqit_count == 0
  end

  test "for_user handles an active proxy user without a MeFile" do
    {:ok, %{user: admin}} =
      Accounts.register_new_user(%{
        alias: "admin-scope-#{System.unique_integer([:positive])}",
        role: "admin",
        date_of_birth: ~D[1990-01-01]
      })

    proxy_user =
      %Qlarius.Accounts.User{}
      |> Qlarius.Accounts.User.registration_changeset(%{
        alias: "proxy-no-mefile-#{System.unique_integer([:positive])}"
      })
      |> Repo.insert!()

    %Qlarius.Accounts.UserProxy{}
    |> Qlarius.Accounts.UserProxy.changeset(%{
      true_user_id: admin.id,
      proxy_user_id: proxy_user.id,
      active: true
    })
    |> Repo.insert!()

    scope = Scope.for_user(admin)

    assert scope.true_user.id == admin.id
    assert scope.user.id == proxy_user.id
    assert scope.user.me_file == nil
    assert scope.home_zip == "NO ZIP"
    assert scope.ads_count == 0
    assert Decimal.equal?(scope.offered_amount, Decimal.new("0.00"))
  end
end
