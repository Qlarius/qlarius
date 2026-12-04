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
end
