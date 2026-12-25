defmodule Qlarius.YouData.TagRecommendations.Report do
  @moduledoc """
  Rollout totals for suggested tags. Counts only: no tag names, answers or
  MeFile ids come out of here.

  Saving a tag rewrites its row, so a tag counts on the day it was last saved.
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.Sponster.Offer
  alias Qlarius.YouData.MeFiles.{MeFileTag, MeFileTagSuggestion}
  alias Qlarius.YouData.TagQuality
  alias Qlarius.YouData.Traits.Trait

  @quality_sample 200

  def build(opts \\ []) do
    days = Keyword.get(opts, :days, 30)
    since = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -days, :day)
    taggers = taggers(since)
    ids = Enum.map(taggers, & &1.me_file_id)

    %{
      days: days,
      tagging_me_files: length(taggers),
      median_topics: median(Enum.map(taggers, & &1.topics)),
      returned_another_day: Enum.count(taggers, &(&1.tagging_days > 1)),
      suggestions: suggestions(since),
      second_chances: second_chances(since),
      quality_warnings: quality_warnings(ids),
      median_current_offers: median(current_offers(ids))
    }
  end

  defp taggers(since) do
    Repo.all(
      from mt in MeFileTag,
        join: t in Trait,
        on: t.id == mt.trait_id,
        where: mt.added_date >= ^since and t.is_skipped_tag == false,
        group_by: mt.me_file_id,
        select: %{
          me_file_id: mt.me_file_id,
          topics: count(coalesce(t.parent_trait_id, t.id), :distinct),
          tagging_days: count(fragment("?::date", mt.added_date), :distinct)
        }
    )
  end

  # Only suggestions a day old: a newer one may still be answered.
  defp suggestions(since) do
    settled = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -1, :day)

    tagged =
      from mt in MeFileTag,
        join: t in Trait,
        on: t.id == mt.trait_id,
        where: mt.me_file_id == parent_as(:suggestion).me_file_id,
        where: t.parent_trait_id == parent_as(:suggestion).trait_id,
        where: mt.added_date >= parent_as(:suggestion).inserted_at

    skipped = from [mt, t] in tagged, where: t.is_skipped_tag == true
    tagged = from [mt, t] in tagged, where: t.is_skipped_tag == false

    rows =
      Repo.all(
        from s in MeFileTagSuggestion,
          as: :suggestion,
          where: s.shown_count > 0 and s.last_shown_at >= ^since and s.last_shown_at < ^settled,
          select: %{
            channel: s.last_channel,
            tagged?: exists(tagged),
            put_off?: s.snooze_count > 0 or not is_nil(s.not_interested_at) or exists(skipped)
          }
      )

    rows
    |> Enum.group_by(& &1.channel)
    |> Map.new(fn {channel, rows} ->
      outcomes = Enum.frequencies_by(rows, &outcome/1)

      {channel,
       %{
         shown: length(rows),
         tagged: Map.get(outcomes, :tagged, 0),
         put_off: Map.get(outcomes, :put_off, 0),
         abandoned: Map.get(outcomes, :abandoned, 0)
       }}
    end)
  end

  # Skipped tags that were seen again in this period.
  defp second_chances(since) do
    answered =
      from mt in MeFileTag,
        join: t in Trait,
        on: t.id == mt.trait_id,
        where: mt.me_file_id == parent_as(:suggestion).me_file_id,
        where: t.parent_trait_id == parent_as(:suggestion).trait_id,
        where: mt.added_date >= parent_as(:suggestion).returned_at

    skipped = from [mt, t] in answered, where: t.is_skipped_tag == true
    tagged = from [mt, t] in answered, where: t.is_skipped_tag == false

    rows =
      Repo.all(
        from s in MeFileTagSuggestion,
          as: :suggestion,
          where: s.returned_at >= ^since,
          select: %{tagged?: exists(tagged), skipped?: exists(skipped)}
      )

    %{
      shown: length(rows),
      tagged: Enum.count(rows, & &1.tagged?),
      skipped_again: Enum.count(rows, & &1.skipped?)
    }
  end

  defp outcome(%{tagged?: true}), do: :tagged
  defp outcome(%{put_off?: true}), do: :put_off
  defp outcome(_row), do: :abandoned

  # Quality rules run per MeFile, so a random sample keeps the report quick.
  defp quality_warnings(ids) do
    sample = Enum.take_random(ids, @quality_sample)

    flagged =
      Enum.count(sample, fn id ->
        id
        |> TagQuality.for_me_file()
        |> Enum.any?(fn {_id, q} -> q.status in [:red, :yellow] end)
      end)

    %{sampled: length(sample), with_warning: flagged}
  end

  defp current_offers(ids) do
    counts =
      from(o in Offer,
        where: o.me_file_id in ^ids and o.is_current == true,
        group_by: o.me_file_id,
        select: {o.me_file_id, count(o.id)}
      )
      |> Repo.all()
      |> Map.new()

    Enum.map(ids, &Map.get(counts, &1, 0))
  end

  defp median([]), do: 0

  defp median(values) do
    values |> Enum.sort() |> Enum.at(div(length(values), 2))
  end
end
