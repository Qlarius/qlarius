defmodule Qlarius.Onboarding.IntroOnboard do
  @moduledoc """
  Tracks whether a newly signed-up consumer is still in `intro_onboard` mode
  on content and Qlink pages.

  Stays active until the consumer either:
    1. spends funds (any debit ledger entry on their wallet), or
    2. engages with an ad (any recorded `AdEvent` for their MeFile).
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Wallets.LedgerEntry
  alias Qlarius.Wallets.LedgerHeader
  alias Qlarius.YouData.MeFiles.MeFile

  def active?(%MeFile{id: id}), do: active?(id)
  def active?(%{user: %{me_file: %MeFile{id: id}}}), do: active?(id)

  def active?(me_file_id) when is_integer(me_file_id) do
    not has_engaged_ad?(me_file_id) and not has_spent_funds?(me_file_id)
  end

  def active?(_), do: false

  def has_engaged_ad?(me_file_id) when is_integer(me_file_id) do
    Repo.exists?(from ae in AdEvent, where: ae.me_file_id == ^me_file_id)
  end

  def has_engaged_ad?(_), do: false

  def has_spent_funds?(me_file_id) when is_integer(me_file_id) do
    Repo.exists?(
      from le in LedgerEntry,
        join: lh in LedgerHeader,
        on: lh.id == le.ledger_header_id,
        where: lh.me_file_id == ^me_file_id and le.amt < 0
    )
  end

  def has_spent_funds?(_), do: false
end
