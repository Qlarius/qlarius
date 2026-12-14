defmodule Qlarius.Onboarding.IntroOnboardTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Accounts
  alias Qlarius.Onboarding.IntroOnboard
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Wallets.LedgerEntry
  alias Qlarius.Wallets.LedgerHeader

  defp register_consumer do
    {:ok, %{user: user, me_file: me_file}} =
      Accounts.register_new_user(%{
        alias: "intro-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+1555011#{:rand.uniform(8999) + 1000}"
      })

    {user, me_file}
  end

  test "returns false for anonymous or nil input" do
    refute IntroOnboard.active?(nil)
    refute IntroOnboard.active?(%{})
    refute IntroOnboard.active?(%{user: nil})
  end

  test "is active for a freshly registered consumer with only pre-funded allowance" do
    {user, me_file} = register_consumer()

    assert IntroOnboard.active?(me_file)
    assert IntroOnboard.active?(%{user: %{user | me_file: me_file}})
  end

  test "permanently deactivates once the consumer spends funds" do
    {_user, me_file} = register_consumer()
    header = Repo.get_by!(LedgerHeader, me_file_id: me_file.id)

    assert IntroOnboard.active?(me_file)

    Repo.insert!(%LedgerEntry{
      ledger_header_id: header.id,
      amt: Decimal.new("-0.50"),
      running_balance: Decimal.new("1.50"),
      description: "Test spend"
    })

    refute IntroOnboard.active?(me_file)
    assert IntroOnboard.has_spent_funds?(me_file.id)
  end

  test "permanently deactivates once the consumer engages with an ad" do
    {_user, me_file} = register_consumer()

    assert IntroOnboard.active?(me_file)

    Repo.insert!(%AdEvent{
      me_file_id: me_file.id,
      offer_bid_amt: Decimal.new("0.25"),
      is_payable: true
    })

    refute IntroOnboard.active?(me_file)
    assert IntroOnboard.has_engaged_ad?(me_file.id)
  end
end
