defmodule Qlarius.YouData.TagQuality do
  @moduledoc """
  Green, yellow, or red for each tagged parent on a MeFile.

  A tag with values is green unless a count, freshness, or consistency rule
  is broken. A tag that is not ripe yet stays green and says some marketers
  will wait. A parent whose only value is a skip is neutral. A parent with
  no tags is absent, so its hole stays plain. Birthdate is not a trait:
  when the MeFile has a date of birth, parent id -1 is always green.
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.QualityConfirmations
  alias Qlarius.YouData.TraitApplicability
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.YouData.Traits.TraitRelationship

  @not_ripe "Some marketers will wait until this is ripe before they target it."

  def for_me_file(me_file_id, now \\ DateTime.utc_now()) do
    rows = tag_rows(me_file_id)
    by_parent = Enum.group_by(rows, & &1.parent_id)
    parent_ids = Map.keys(by_parent)
    parents = parent_rules(parent_ids)
    today = DateTime.to_date(now)

    presence = presence(rows)
    child_owner = Map.new(rows, &{&1.trait_id, &1.parent_id})
    relationships = relationships(MapSet.to_list(presence) ++ parent_ids)
    names = names_for(relationships, parents, rows)
    confirmed = QualityConfirmations.prepare(me_file_id, now)
    missing = missing_prerequisites(me_file_id, relationships, presence)

    Enum.reduce(by_parent, %{}, fn {parent_id, parent_rows}, acc ->
      parent = Map.get(parents, parent_id)

      if parent do
        reasons =
          []
          |> maybe(
            fn parent, rows -> count_reason(parent, rows, confirmed.counts) end,
            parent,
            parent_rows
          )
          |> maybe(&freshness_reason/3, parent, parent_rows, today)
          |> maybe(
            fn rows ->
              unless exclusive_covered_by_conflict?(
                       parent_id,
                       rows,
                       relationships,
                       presence,
                       child_owner
                     ) do
                exclusive_mix_reason(rows)
              end
            end,
            parent_rows
          )
          |> Kernel.++(
            consistency_reasons(
              parent_id,
              relationships,
              presence,
              child_owner,
              names,
              confirmed.conflicts
            )
          )
          |> Kernel.++(Map.get(missing, parent_id, []))
          |> collapse_confirmed()

        Map.put(acc, parent_id, %{status: status(reasons, parent_rows), reasons: reasons})
      else
        acc
      end
    end)
    |> put_birthdate(me_file_id)
  end

  defp missing_prerequisites(me_file_id, relationships, presence) do
    conditional =
      for %{kind: "prerequisite", trait_id: id} <- relationships, id in presence, do: id

    applicable = TraitApplicability.allowed_parent_ids(me_file_id, conditional)
    missing = conditional |> Enum.uniq() |> Enum.reject(&(&1 in applicable))

    editors =
      if missing == [] do
        %{}
      else
        from(r in TraitRelationship,
          join: answer in Trait,
          on: answer.id == r.related_trait_id,
          join: parent in Trait,
          on: parent.id == answer.parent_trait_id,
          where: r.kind == "prerequisite" and r.trait_id in ^missing,
          where:
            answer.is_active and not answer.is_skipped_tag and parent.is_active and
              is_nil(parent.parent_trait_id) and parent.id != r.trait_id,
          order_by: [asc: r.trait_id, asc: r.id],
          distinct: r.trait_id,
          select: {r.trait_id, %{id: parent.id, name: parent.trait_name}}
        )
        |> Repo.all()
        |> Map.new()
      end

    Map.new(missing, fn id ->
      editor = editors[id]

      text =
        if editor do
          "This tag is still saved but doesn’t count toward progress. Review #{editor.name} or remove this answer if it’s out of date."
        else
          "This tag is still saved but doesn’t count toward progress. Remove this answer if it’s out of date."
        end

      {id, [reason(:red, :prerequisite, text, %{prerequisite_editor: editor})]}
    end)
  end

  defp put_birthdate(quality, me_file_id) do
    born? =
      Repo.exists?(
        from m in MeFile,
          where: m.id == ^me_file_id and not is_nil(m.date_of_birth)
      )

    if born?, do: Map.put(quality, -1, %{status: :green, reasons: []}), else: quality
  end

  defp maybe(reasons, fun, rows) do
    case fun.(rows) do
      nil -> reasons
      reason -> [reason | reasons]
    end
  end

  defp maybe(reasons, fun, a, b) do
    case fun.(a, b) do
      nil -> reasons
      reason -> [reason | reasons]
    end
  end

  defp maybe(reasons, fun, a, b, c) do
    case fun.(a, b, c) do
      nil -> reasons
      reason -> [reason | reasons]
    end
  end

  defp tag_rows(me_file_id) do
    Repo.all(
      from mt in MeFileTag,
        join: t in Trait,
        on: mt.trait_id == t.id,
        where: mt.me_file_id == ^me_file_id,
        select: %{
          trait_id: t.id,
          parent_id: coalesce(t.parent_trait_id, t.id),
          name: t.trait_name,
          skip?: t.is_skipped_tag,
          exclusive?: t.is_exclusive or t.is_skipped_tag,
          added_date: mt.added_date
        }
    )
  end

  defp parent_rules([]), do: %{}

  defp parent_rules(parent_ids) do
    Repo.all(
      from t in Trait,
        where: t.id in ^parent_ids,
        select: %{
          id: t.id,
          name: t.trait_name,
          input_type: t.input_type,
          ideal_min_tags: t.ideal_min_tags,
          ideal_max_tags: t.ideal_max_tags,
          hard_max_tags: t.hard_max_tags,
          unripe_days: t.unripe_days,
          ripen_days: t.ripen_days,
          stale_days: t.stale_days,
          expired_days: t.expired_days
        }
    )
    |> Map.new(&{&1.id, &1})
  end

  defp presence(rows) do
    Enum.reduce(rows, MapSet.new(), fn row, set ->
      if row.skip? do
        set
      else
        set |> MapSet.put(row.trait_id) |> MapSet.put(row.parent_id)
      end
    end)
  end

  defp relationships([]), do: []

  defp relationships(ids) do
    ids = Enum.uniq(ids)

    # `excludes` is marketer targeting advice, never a statement about the
    # person, so data quality never reads it.
    Repo.all(
      from r in TraitRelationship,
        where: (r.trait_id in ^ids or r.related_trait_id in ^ids) and r.kind != "excludes"
    )
  end

  defp names_for(relationships, parents, rows) do
    known =
      Map.merge(
        Map.new(parents, fn {id, parent} -> {id, parent.name} end),
        Map.new(rows, &{&1.trait_id, &1.name})
      )

    missing =
      relationships
      |> Enum.flat_map(&[&1.trait_id, &1.related_trait_id])
      |> Enum.uniq()
      |> Enum.reject(&Map.has_key?(known, &1))

    extra =
      if missing == [] do
        %{}
      else
        Repo.all(from t in Trait, where: t.id in ^missing, select: {t.id, t.trait_name})
        |> Map.new()
      end

    Map.merge(known, extra)
  end

  defp count_reason(parent, rows, confirmed_counts) do
    values = Enum.reject(rows, & &1.skip?)

    cond do
      parent.input_type != "multi_select" ->
        nil

      values == [] ->
        nil

      parent.ideal_min_tags == nil and parent.ideal_max_tags == nil and
          parent.hard_max_tags == nil ->
        nil

      true ->
        case count_band(parent, length(values)) do
          %{confirmable: true} = reason ->
            case Map.get(confirmed_counts, parent.id) do
              %DateTime{} = confirmed_at -> confirmed_reason(reason, confirmed_at)
              _ -> reason
            end

          other ->
            other
        end
    end
  end

  defp count_band(parent, count) do
    min = parent.ideal_min_tags
    max = parent.ideal_max_tags
    hard = parent.hard_max_tags
    limit = max || hard

    # One value over the recommended limit is often accurate, so it stays a
    # yellow warning the person can confirm.
    cond do
      hard != nil and count > hard and count > limit + 1 ->
        reason(:red, :count, count_limit_text(:red, count, limit), %{confirmable: true})

      limit != nil and count > limit ->
        reason(:yellow, :count, count_limit_text(:yellow, count, limit), %{confirmable: true})

      min != nil and count < min ->
        reason(:yellow, :count, "Fewer than usual")

      true ->
        nil
    end
  end

  defp count_limit_text(:red, count, limit) do
    "#{count} values selected. Keep it to #{limit} or fewer."
  end

  defp count_limit_text(:yellow, count, limit) do
    "#{count} values selected. #{limit} or fewer is recommended."
  end

  defp exclusive_covered_by_conflict?(parent_id, rows, relationships, presence, child_owner) do
    exclusive_ids =
      for row <- rows, row.exclusive?, into: MapSet.new(), do: row.trait_id

    if MapSet.size(exclusive_ids) == 0 do
      false
    else
      Enum.any?(relationships, fn rel ->
        rel.kind == "conflicts" and
          present?(rel.trait_id, presence) and
          present?(rel.related_trait_id, presence) and
          owner(rel.trait_id, child_owner) == parent_id and
          owner(rel.related_trait_id, child_owner) == parent_id and
          (MapSet.member?(exclusive_ids, rel.trait_id) or
             MapSet.member?(exclusive_ids, rel.related_trait_id))
      end)
    end
  end

  defp exclusive_mix_reason(rows) do
    {exclusive, others} = Enum.split_with(rows, & &1.exclusive?)

    if exclusive != [] and others != [] do
      text =
        case exclusive do
          [%{name: name}] when is_binary(name) and name != "" ->
            ~s("#{name}" shouldn't be combined with other answers.)

          _ ->
            "Exclusive answer combined with other answers."
        end

      reason(:yellow, :exclusive, text)
    end
  end

  defp freshness_reason(parent, rows, today) do
    case latest_added(rows) do
      %NaiveDateTime{} = added ->
        age = Date.diff(today, NaiveDateTime.to_date(added))
        freshness_band(parent, age)

      _ ->
        nil
    end
  end

  defp latest_added(rows) do
    rows
    |> Enum.map(& &1.added_date)
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      dates -> Enum.max(dates)
    end
  end

  defp freshness_band(parent, age) do
    cond do
      parent.unripe_days == nil and parent.ripen_days == nil and parent.stale_days == nil and
          parent.expired_days == nil ->
        nil

      parent.unripe_days != nil and age < parent.unripe_days ->
        reason(:green, :unripe, @not_ripe)

      parent.ripen_days != nil and age < parent.ripen_days ->
        reason(:green, :ripen, @not_ripe)

      parent.expired_days != nil and age > parent.expired_days ->
        reason(:red, :expired, "Out of date. Saving confirms these values.")

      parent.stale_days != nil and age > parent.stale_days ->
        reason(:yellow, :stale, "Due for a review. Saving confirms these values.")

      true ->
        nil
    end
  end

  defp consistency_reasons(parent_id, relationships, presence, child_owner, names, confirmed) do
    Enum.flat_map(relationships, fn relationship ->
      case relationship.kind do
        "conflicts" ->
          conflict_reasons(parent_id, relationship, presence, child_owner, names, confirmed)

        "requires" ->
          require_reasons(parent_id, relationship, presence, child_owner, names)

        _ ->
          []
      end
    end)
  end

  defp conflict_reasons(parent_id, relationship, presence, child_owner, names, confirmed) do
    left = relationship.trait_id
    right = relationship.related_trait_id

    if present?(left, presence) and present?(right, presence) do
      owners = [owner(left, child_owner), owner(right, child_owner)]

      if parent_id in owners do
        other = if owner(left, child_owner) == parent_id, do: right, else: left
        local = if other == right, do: left, else: right

        reason = %{
          status: if(relationship.severity == "soft", do: :yellow, else: :red),
          check: :conflict,
          text: conflict_text(relationship, names, parent_id, local, other),
          tag: tag_side(other, child_owner, names),
          relationship_id: relationship.id,
          confirmable: true
        }

        case Map.get(confirmed, relationship.id) do
          %DateTime{} = confirmed_at -> [confirmed_reason(reason, confirmed_at)]
          _ -> [reason]
        end
      else
        []
      end
    else
      []
    end
  end

  defp require_reasons(parent_id, relationship, presence, child_owner, names) do
    needed = relationship.trait_id
    other = relationship.related_trait_id

    if present?(needed, presence) and not present?(other, presence) and
         owner(needed, child_owner) == parent_id do
      [reason(:yellow, :requires, require_text(relationship, names, other))]
    else
      []
    end
  end

  defp present?(id, presence), do: MapSet.member?(presence, id)

  defp owner(id, child_owner), do: Map.get(child_owner, id, id)

  defp tag_side(id, child_owner, names) do
    parent_id = owner(id, child_owner)

    if parent_id == id do
      %{parent_id: id, parent: Map.get(names, id, "Tag"), value: nil}
    else
      %{
        parent_id: parent_id,
        parent: Map.get(names, parent_id, "Tag"),
        value: Map.get(names, id, "Tag")
      }
    end
  end

  defp conflict_text(%{note: note}, _names, _parent_id, _local_id, _other_id)
       when is_binary(note) and note != "",
       do: rephrase_combination(note)

  defp conflict_text(%{severity: "soft"}, names, parent_id, local_id, other_id) do
    other = Map.get(names, other_id, "another tag")

    subject =
      if local_id == parent_id do
        Map.get(names, parent_id, "Tag")
      else
        "#{Map.get(names, local_id, "Tag")} (#{Map.get(names, parent_id, "Tag")})"
      end

    "#{subject} is unusual with #{other}. Keep both if accurate."
  end

  defp conflict_text(_relationship, names, _parent_id, _local_id, other_id) do
    "Conflicts with #{Map.get(names, other_id, "another tag")}"
  end

  # Catalog notes are stored as "{a} can't be combined with {b}."
  # The sheet reads "{a} combined with {b} does not make sense."
  defp rephrase_combination(note) do
    case String.replace(note, "can't be combined with", "combined with", global: false) do
      ^note ->
        note

      rephrased ->
        if String.ends_with?(rephrased, ".") do
          String.replace_suffix(rephrased, ".", " does not make sense.")
        else
          rephrased <> " does not make sense."
        end
    end
  end

  defp require_text(%{note: note}, _names, _other) when is_binary(note) and note != "", do: note

  defp require_text(_relationship, names, other_id) do
    "Usually comes with #{Map.get(names, other_id, "another tag")}"
  end

  defp reason(status, check, text, extra \\ %{}) do
    Map.merge(%{status: status, check: check, text: text}, extra)
  end

  # Green and :confirmed keep the tag light green. concern_status is the
  # warning color the sheet still shows under the tag. withdraw_ids lets
  # that sheet delete the override without a save.
  defp confirmed_reason(reason, confirmed_at) do
    id = Map.get(reason, :relationship_id)

    reason
    |> Map.drop([:confirmable, :tag, :relationship_id])
    |> Map.merge(%{
      status: :green,
      concern_status: reason.status,
      check: :confirmed,
      confirmed_at: confirmed_at,
      withdraw_kind: if(reason.check == :count, do: "count", else: "conflict"),
      withdraw_ids: if(is_integer(id), do: [id], else: [])
    })
  end

  defp collapse_confirmed(reasons) do
    Enum.reduce(reasons, [], fn
      %{check: :confirmed, text: text} = reason, acc ->
        case Enum.split_while(acc, &(!match?(%{check: :confirmed, text: ^text}, &1))) do
          {head, [existing | tail]} ->
            merged = %{
              existing
              | withdraw_ids: Enum.uniq(existing.withdraw_ids ++ reason.withdraw_ids),
                concern_status: worse_status(existing.concern_status, reason.concern_status)
            }

            head ++ [merged | tail]

          {_, []} ->
            acc ++ [reason]
        end

      reason, acc ->
        acc ++ [reason]
    end)
  end

  defp status(reasons, rows) do
    case worst(reasons) do
      :green -> if skip_only?(rows), do: :skipped, else: :green
      other -> other
    end
  end

  defp skip_only?(rows), do: rows != [] and Enum.all?(rows, & &1.skip?)

  defp worst([]), do: :green

  defp worst(reasons) do
    reasons
    |> Enum.map(& &1.status)
    |> Enum.max_by(&status_rank/1)
  end

  defp worse_status(left, right) do
    if status_rank(left) >= status_rank(right), do: left, else: right
  end

  defp status_rank(:red), do: 2
  defp status_rank(:yellow), do: 1
  defp status_rank(_), do: 0
end
