defmodule Qlarius.Sponster.NewSponsorships do
  @moduledoc """
  Whether Home may say "New sponsorships are available".

  True only when an offer created since the person last opened Ads is still
  current and its campaign is live. It waits until tagging has been quiet for a
  while and never says how many or how much, so the news cannot be read as the
  result of one answer. Ads itself always shows every offer at once.
  """

  import Ecto.Query

  alias Qlarius.Nudges.MeFileNudge
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.CampaignFilters
  alias Qlarius.Sponster.{Offer, Offers}
  alias Qlarius.YouData.MeFiles.MeFileTag

  @key "new_sponsorships"
  @quiet_seconds 60 * 60

  def available?(me_file_id, now \\ DateTime.utc_now()) do
    case last_opened_at(me_file_id) do
      nil ->
        mark_seen(me_file_id, now)
        false

      since ->
        new_offer?(me_file_id, since, now) and not tagged_recently?(me_file_id, now)
    end
  end

  @doc "Called when Ads opens: everything there now is no longer news."
  def mark_seen(me_file_id, now \\ DateTime.utc_now()) do
    now = DateTime.truncate(now, :second)

    Repo.insert!(
      %MeFileNudge{me_file_id: me_file_id, nudge_key: @key, last_tapped_at: now},
      on_conflict: [set: [last_tapped_at: now, updated_at: now]],
      conflict_target: [:me_file_id, :nudge_key]
    )

    :ok
  end

  defp last_opened_at(me_file_id) do
    Repo.one(
      from n in MeFileNudge,
        where: n.me_file_id == ^me_file_id and n.nudge_key == @key,
        select: n.last_tapped_at
    )
  end

  defp new_offer?(me_file_id, since, now) do
    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file_id and o.is_current == true,
      where: o.created_at > ^DateTime.to_naive(since),
      select: struct(o, [:target_band_id])
    )
    |> CampaignFilters.live_now(DateTime.to_naive(now))
    |> Repo.all()
    |> Offers.live_eligible_offers(me_file_id)
    |> Enum.any?()
  end

  defp tagged_recently?(me_file_id, now) do
    quiet_since = now |> DateTime.add(-@quiet_seconds, :second) |> DateTime.to_naive()

    Repo.exists?(
      from t in MeFileTag, where: t.me_file_id == ^me_file_id and t.modified_date > ^quiet_since
    )
  end
end
