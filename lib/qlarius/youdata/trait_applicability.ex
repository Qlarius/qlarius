defmodule Qlarius.YouData.TraitApplicability do
  import Ecto.Query

  alias Qlarius.MeCP.Capsules.Scope
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.Traits.{Trait, TraitRelationship}

  @doc """
  Returns a `MapSet` of the requested parent trait IDs that apply to this MeFile.

  A parent applies if it has no `prerequisite` links or if any of their answer
  traits are saved on this MeFile and still active, non-Skip answers of another
  active parent. Rules are evaluated directly, without following other links.

  Options:

    * `:protected_triggers` — defaults to `true` for the private MeFile.
      Pass `false` for Home, Ads, or Qai: a parent with any Very Personal
      trigger is excluded, even if a different trigger would qualify.
    * `:scope` — an optional `Qlarius.MeCP.Capsules.Scope` struct. Both the
      requested parent and every configured trigger's parent must be within
      its category, trait and sensitivity allowlists. This option cannot
      override `protected_triggers: false`.

  Pass the ID of the MeFile already authorized by the caller.
  """
  def allowed_parent_ids(me_file_id, parent_ids, opts \\ []) when is_integer(me_file_id) do
    case Enum.uniq(parent_ids) do
      [] ->
        MapSet.new()

      ids ->
        from(parent in Trait,
          as: :applicable_parent,
          where: parent.id in ^ids and is_nil(parent.parent_trait_id),
          where: ^predicate(me_file_id, opts),
          select: parent.id
        )
        |> Repo.all()
        |> MapSet.new()
    end
  end

  @doc false
  # For composable queries that name their parent Trait binding :applicable_parent.
  def predicate(me_file_id, opts \\ []) do
    rules =
      from r in TraitRelationship,
        where: r.trait_id == parent_as(:applicable_parent).id and r.kind == "prerequisite"

    matches =
      from r in rules,
        join: child in Trait,
        on: child.id == r.related_trait_id,
        join: trigger in Trait,
        on: trigger.id == child.parent_trait_id,
        join: tag in MeFileTag,
        on: tag.trait_id == child.id and tag.me_file_id == ^me_file_id,
        where:
          child.is_active and not child.is_skipped_tag and trigger.is_active and
            is_nil(trigger.parent_trait_id) and trigger.id != r.trait_id

    eligibility = dynamic(not exists(subquery(rules)) or exists(subquery(matches)))
    scope = Keyword.get(opts, :scope)

    eligibility
    |> restrict_parent(scope)
    |> restrict_triggers(
      rules,
      trigger_scope(scope, Keyword.get(opts, :protected_triggers, true))
    )
  end

  defp restrict_parent(eligibility, nil), do: eligibility

  defp restrict_parent(eligibility, %Scope{} = scope) do
    visible = scoped_parent_ids(scope)

    dynamic([applicable_parent: parent], parent.id in subquery(visible) and ^eligibility)
  end

  defp trigger_scope(scope, true), do: scope
  defp trigger_scope(nil, false), do: Scope.all()
  defp trigger_scope(%Scope{} = scope, false), do: %{scope | include_very_personal: false}

  defp restrict_triggers(eligibility, _rules, nil), do: eligibility

  defp restrict_triggers(eligibility, rules, %Scope{} = scope) do
    visible = scoped_parent_ids(scope)

    restricted =
      from r in rules,
        left_join: child in Trait,
        on: child.id == r.related_trait_id,
        where: is_nil(child.parent_trait_id) or child.parent_trait_id not in subquery(visible)

    dynamic(not exists(subquery(restricted)) and ^eligibility)
  end

  defp scoped_parent_ids(%Scope{} = scope) do
    scores = if scope.include_very_personal == true, do: [0, 1, 2], else: [0, 1]

    from(t in Trait,
      where: is_nil(t.parent_trait_id) and t.sensitivity_score in ^scores,
      select: t.id
    )
    |> restrict_axis(:trait_category_id, scope.category_ids)
    |> restrict_axis(:id, scope.trait_ids)
  end

  defp restrict_axis(query, _field, :all), do: query
  defp restrict_axis(query, field, ids), do: where(query, [t], field(t, ^field) in ^ids)
end
