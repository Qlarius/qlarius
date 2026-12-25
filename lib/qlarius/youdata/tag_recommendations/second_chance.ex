defmodule Qlarius.YouData.TagRecommendations.SecondChance do
  @moduledoc """
  When a skipped tag may be offered once more, in Builder only.

  A skip rests for at least 30 days. After that the tag comes back when one added
  since then links to it, or after 180 days when the person has kept tagging. The
  skip stays on file unless they change it. Skipping again is for good, and so is
  telling Qai to stop.

  This is about time and history alone. Whether a tag is worth a second ask is
  up to the caller, and being worth more never shortens the wait.
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.TagRecommendations.History
  alias Qlarius.YouData.Traits.{Trait, TraitRelationship}

  @rest_days 30
  @long_rest_days 180
  @active_topics 3

  @doc "What to say on each skipped tag that may come back, by parent id."
  def reasons(me_file_id, history, now) do
    case me_file_id |> skips() |> Enum.filter(&rested?(&1, history[&1.parent_id], now)) do
      [] -> %{}
      rested -> reasons_for(me_file_id, rested, now)
    end
  end

  defp reasons_for(me_file_id, rested, now) do
    first_skip = rested |> Enum.map(& &1.skipped_at) |> Enum.min(DateTime)
    tags = tags_added_since(me_file_id, first_skip)
    links = links(tags, Enum.map(rested, & &1.parent_id))

    for skip <- rested, reason = reason(skip, tags, links, now), into: %{} do
      {skip.parent_id, reason}
    end
  end

  # Everyday tags only: a skip on a sensitive one stands.
  defp skips(me_file_id) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: t.id == mt.trait_id,
      join: p in Trait,
      on: p.id == t.parent_trait_id,
      where: mt.me_file_id == ^me_file_id and p.sensitivity_score == 0,
      group_by: p.id,
      having: fragment("bool_and(?)", t.is_skipped_tag),
      select: %{parent_id: p.id, skipped_at: max(mt.added_date)}
    )
    |> Repo.all()
    |> Enum.map(&%{&1 | skipped_at: DateTime.from_naive!(&1.skipped_at, "Etc/UTC")})
  end

  defp rested?(skip, row, now) do
    DateTime.diff(now, skip.skipped_at, :day) >= @rest_days and
      not History.suppressed?(row, now) and not skipped_again?(skip, row)
  end

  # Dates are kept to the second, so a quick second skip can share one.
  defp skipped_again?(skip, %{returned_at: %DateTime{} = returned_at}),
    do: DateTime.compare(skip.skipped_at, returned_at) != :lt

  defp skipped_again?(_skip, _row), do: false

  defp reason(skip, tags, links, now) do
    since = Enum.filter(tags, &(DateTime.compare(&1.added_at, skip.skipped_at) == :gt))
    source = Enum.find(since, &linked?(&1, skip.parent_id, links))

    cond do
      source -> "Goes with your #{source.parent_name} tag"
      long_rested?(skip, now) and active?(since) -> "Another look?"
      true -> nil
    end
  end

  # The reason names the tag on screen, so only an Everyday one may bring
  # another back.
  defp linked?(%{sensitivity: 0} = tag, target_id, links) do
    Enum.any?([tag.trait_id, tag.parent_id], &MapSet.member?(links, {&1, target_id}))
  end

  defp linked?(_tag, _target_id, _links), do: false

  defp long_rested?(skip, now),
    do: DateTime.diff(now, skip.skipped_at, :day) >= @long_rest_days

  defp active?(tags),
    do: tags |> Enum.uniq_by(& &1.parent_id) |> length() >= @active_topics

  defp tags_added_since(me_file_id, since) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: t.id == mt.trait_id,
      join: p in Trait,
      on: p.id == coalesce(t.parent_trait_id, t.id),
      where: mt.me_file_id == ^me_file_id and t.is_skipped_tag == false,
      where: mt.added_date > ^DateTime.to_naive(since),
      order_by: [desc: mt.added_date, desc: mt.id],
      select: %{
        trait_id: t.id,
        parent_id: p.id,
        parent_name: p.trait_name,
        sensitivity: p.sensitivity_score,
        added_at: mt.added_date
      }
    )
    |> Repo.all()
    |> Enum.map(&%{&1 | added_at: DateTime.from_naive!(&1.added_at, "Etc/UTC")})
  end

  # `requires` reads one way, as in TagRecommendations: the tag on file is the
  # source and the tag to ask about is the target.
  defp links(tags, target_ids) do
    source_ids = tags |> Enum.flat_map(&[&1.trait_id, &1.parent_id]) |> Enum.uniq()

    from(r in TraitRelationship,
      join: t in Trait,
      on: t.id == r.related_trait_id,
      where: r.kind == "requires" and r.trait_id in ^source_ids,
      where: coalesce(t.parent_trait_id, t.id) in ^target_ids,
      select: {r.trait_id, coalesce(t.parent_trait_id, t.id)}
    )
    |> Repo.all()
    |> MapSet.new()
  end
end
