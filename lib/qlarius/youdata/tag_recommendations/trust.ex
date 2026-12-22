defmodule Qlarius.YouData.TagRecommendations.Trust do
  @moduledoc """
  How sensitive a suggested tag may be for one MeFile.

  Everyday tags come first. Personal tags wait until the person has added a
  first set of tags over a few days; the first one they open shows the notice.
  Very personal tags also wait for that notice to be accepted and for a longer
  history, and the first one opened in Builder asks for a separate yes. This
  limits only what is suggested: every tag is always open in the Index.
  """

  import Ecto.Query

  alias Qlarius.Accounts.Acknowledgements
  alias Qlarius.Nudges.MeFileNudge
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.{MeFile, MeFileTag}
  alias Qlarius.YouData.Traits.Trait

  @personal 1
  @very_personal 2

  # Distinct tagged traits, not counting a Skip, and days since joining.
  @personal_after {10, 3}
  @very_personal_after {25, 14}

  @very_personal_key "very_personal_tags"
  @first_wait_days 30
  @later_wait_days 180

  @doc "The highest sensitivity Builder may suggest now, where opening a tag asks first."
  def builder_level(me_file_id, now \\ DateTime.utc_now()) do
    earned = earned_level(me_file_id, now)

    if earned == @very_personal and
         (not Acknowledgements.accepted?(me_file_id) or resting?(me_file_id, now)),
       do: @personal,
       else: earned
  end

  @doc "The highest sensitivity Qai may bring up now. Never Very personal."
  def chat_level(me_file_id, now \\ DateTime.utc_now()) do
    if Acknowledgements.accepted?(me_file_id),
      do: min(earned_level(me_file_id, now), @personal),
      else: 0
  end

  @doc "The level a person's own activity has earned, before any notice or yes."
  def earned_level(me_file_id, now \\ DateTime.utc_now()) do
    tagged = tagged_count(me_file_id)
    days = days_since_joining(me_file_id, now)

    cond do
      earned?(@very_personal_after, tagged, days) -> @very_personal
      earned?(@personal_after, tagged, days) -> @personal
      true -> 0
    end
  end

  def very_personal_included?(me_file_id) do
    Repo.exists?(
      from n in MeFileNudge,
        where:
          n.me_file_id == ^me_file_id and n.nudge_key == @very_personal_key and
            not is_nil(n.completed_at)
    )
  end

  def include_very_personal(me_file_id, now \\ DateTime.utc_now()) do
    now = DateTime.truncate(now, :second)
    save(me_file_id, @very_personal_key, set: [completed_at: now, updated_at: now])
  end

  @doc "Not now: Very personal tags rest for a month, then for six."
  def put_off_very_personal(me_file_id, now \\ DateTime.utc_now()) do
    days = if put_off_before?(me_file_id), do: @later_wait_days, else: @first_wait_days
    rest(me_file_id, days, now)
  end

  @doc "Takes back a yes. Saved tags are not touched."
  def leave_out_very_personal(me_file_id, now \\ DateTime.utc_now()) do
    rest(me_file_id, @later_wait_days, now)
  end

  defp rest(me_file_id, days, now) do
    now = DateTime.truncate(now, :second)

    save(me_file_id, @very_personal_key,
      inc: [dismissed_count: 1],
      set: [
        completed_at: nil,
        dismissed_at: now,
        dismissed_until: DateTime.add(now, days, :day),
        updated_at: now
      ]
    )
  end

  defp earned?({tags, days}, tagged, joined), do: tagged >= tags and joined >= days

  defp tagged_count(me_file_id) do
    Repo.one(
      from mt in MeFileTag,
        join: t in Trait,
        on: t.id == mt.trait_id,
        where: mt.me_file_id == ^me_file_id and t.is_skipped_tag == false,
        select: count(coalesce(t.parent_trait_id, t.id), :distinct)
    )
  end

  defp days_since_joining(me_file_id, now) do
    joined = Repo.one!(from m in MeFile, where: m.id == ^me_file_id, select: m.created_at)
    NaiveDateTime.diff(DateTime.to_naive(now), joined, :day)
  end

  defp resting?(me_file_id, now) do
    Repo.exists?(
      from n in MeFileNudge,
        where:
          n.me_file_id == ^me_file_id and n.nudge_key == @very_personal_key and
            is_nil(n.completed_at) and n.dismissed_until > ^now
    )
  end

  defp put_off_before?(me_file_id) do
    Repo.exists?(
      from n in MeFileNudge,
        where:
          n.me_file_id == ^me_file_id and n.nudge_key == @very_personal_key and
            n.dismissed_count > 0
    )
  end

  defp save(me_file_id, key, changes) do
    fresh = Keyword.merge(changes[:set], changes[:inc] || [])

    %MeFileNudge{me_file_id: me_file_id, nudge_key: key}
    |> struct!(Keyword.delete(fresh, :updated_at))
    |> Repo.insert!(on_conflict: changes, conflict_target: [:me_file_id, :nudge_key])

    :ok
  end
end
