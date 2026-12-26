defmodule Qlarius.Sponster.Campaigns.TargetPrerequisites do
  import Ecto.Query

  alias Qlarius.Repo

  alias Qlarius.Sponster.Campaigns.{
    TargetBand,
    TargetBandTraitGroup,
    Targets,
    TraitGroup,
    TraitGroupTrait
  }

  alias Qlarius.YouData.Traits.{Trait, TraitRelationship}

  def transaction(fun) do
    Repo.transaction(fn ->
      lock_catalog!()

      case fun.() do
        {:ok, result} -> result
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # Take the same transaction lock before changing the catalog or referencing it in a write.
  def lock_catalog! do
    Repo.query!("SELECT pg_advisory_xact_lock($1, $2)", [194_483_001, 1])
    :ok
  end

  def validate_catalog_change(trait_id) when is_integer(trait_id) do
    lock_catalog!()

    inbound =
      from(edge in TraitRelationship,
        join: trigger in assoc(edge, :related_trait),
        where:
          edge.kind == "prerequisite" and
            (trigger.id == ^trait_id or trigger.parent_trait_id == ^trait_id),
        select: edge.trait_id
      )

    rules =
      from(parent in Trait, where: parent.id == ^trait_id or parent.id in subquery(inbound))
      |> load_rules()

    bands =
      case Map.keys(rules) do
        [] ->
          []

        parent_ids ->
          from(member in TraitGroupTrait,
            join: trait in assoc(member, :trait),
            where: coalesce(trait.parent_trait_id, trait.id) in ^parent_ids,
            select: member.trait_group_id
          )
          |> bands_using_groups()
      end

    catalog_issues =
      for {parent_id, %{issues: [_ | _] = issues}} <- Enum.sort(rules),
          do: %{parent_trait_id: parent_id, issues: issues}

    result(catalog_issues, band_issues(bands, rules))
  end

  def validate_bands(bands) do
    result([], band_issues(bands, rules_for_bands(bands)))
  end

  def validate_target(target_id) when is_integer(target_id),
    do: target_id |> Targets.get_bands_for_target() |> validate_bands()

  def validate_target(nil), do: :ok

  def validate_group_change(group_id, trait_ids) do
    bands =
      from(link in TargetBandTraitGroup,
        where: link.trait_group_id == ^group_id,
        select: link.target_band_id
      )
      |> load_bands()

    traits = Enum.map(trait_ids, &%{id: &1})

    bands
    |> Enum.map(fn band ->
      groups =
        Enum.map(band.trait_groups, fn group ->
          if group.id == group_id, do: %{group | traits: traits}, else: group
        end)

      %{band | trait_groups: groups}
    end)
    |> validate_bands()
  end

  def rules_for_bands(bands) do
    bands
    |> Enum.flat_map(& &1.trait_groups)
    |> rules_for_groups()
  end

  def rules_for_groups(groups) do
    case groups |> Enum.flat_map(&Enum.map(&1.traits, fn trait -> trait.id end)) |> Enum.uniq() do
      [] ->
        %{}

      ids ->
        parents =
          from(answer in Trait,
            where: answer.id in ^ids,
            select: coalesce(answer.parent_trait_id, answer.id)
          )

        from(parent in Trait, where: parent.id in subquery(parents))
        |> load_rules()
    end
  end

  def valid_groups?(groups, rules), do: issues_for_groups(groups, rules) == []

  def affected_bands_for_ids([]), do: []

  def affected_bands_for_ids(band_ids) do
    from(link in TargetBandTraitGroup,
      join: member in TraitGroupTrait,
      on: member.trait_group_id == link.trait_group_id,
      join: trait in assoc(member, :trait),
      join: parent in Trait,
      on: parent.id == coalesce(trait.parent_trait_id, trait.id),
      where: link.target_band_id in ^band_ids and parent.prerequisite_for_targeting == true,
      select: link.target_band_id,
      distinct: true
    )
    |> Repo.all()
    |> case do
      [] -> []
      ids -> load_bands(ids)
    end
  end

  defp load_bands(band_ids) when is_list(band_ids) do
    from(band in TargetBand, where: band.id in ^band_ids)
    |> preload_bands()
  end

  defp load_bands(band_id_query) do
    from(band in TargetBand, where: band.id in subquery(band_id_query))
    |> preload_bands()
  end

  defp preload_bands(query) do
    query |> order_by([band], band.id) |> preload(trait_groups: :traits) |> Repo.all()
  end

  defp bands_using_groups(group_id_query) do
    from(link in TargetBandTraitGroup,
      where: link.trait_group_id in subquery(group_id_query),
      select: link.target_band_id
    )
    |> load_bands()
  end

  defp load_rules(parents) do
    rules =
      from(parent in parents,
        where: parent.prerequisite_for_targeting == true,
        left_join: edge in TraitRelationship,
        on: edge.trait_id == parent.id and edge.kind == "prerequisite",
        left_join: trigger in assoc(edge, :related_trait),
        left_join: topic in assoc(trigger, :parent_trait),
        on: is_nil(topic.parent_trait_id),
        select:
          {parent.id, parent.is_active, parent.parent_trait_id, edge.related_trait_id,
           trigger.is_active, trigger.is_skipped_tag, topic.id, topic.is_active,
           topic.sensitivity_score, topic.trait_name}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0))
      |> Map.new(&build_rule/1)

    case Map.keys(rules) do
      [] ->
        rules

      ids ->
        answers =
          from(trait in Trait,
            where: trait.parent_trait_id in ^ids,
            select: {trait.parent_trait_id, trait.id}
          )
          |> Repo.all()
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

        Map.new(rules, fn {id, rule} ->
          {id, Map.put(rule, :answers, MapSet.new([id | Map.get(answers, id, [])]))}
        end)
    end
  end

  defp build_rule({parent_id, [{_, active, parent_of_parent, _, _, _, _, _, _, _} | _] = rows}) do
    {triggers, issues} =
      rows
      |> Enum.sort_by(&elem(&1, 3))
      |> Enum.reduce({MapSet.new(), []}, fn
        {_, _, _, nil, _, _, _, _, _, _}, {triggers, issues} ->
          {triggers, [:no_triggers | issues]}

        {_, _, _, id, true, false, topic_id, true, score, name}, {triggers, issues}
        when topic_id != parent_id ->
          if (score || 0) >= 2 or String.downcase(String.trim(name || "")) == "gender identity" do
            {triggers, [{:very_personal_trigger, id} | issues]}
          else
            {MapSet.put(triggers, id), issues}
          end

        {_, _, _, id, _, _, _, _, _, _}, {triggers, issues} ->
          {triggers, [{:invalid_trigger, id} | issues]}
      end)

    issues =
      if active == true and is_nil(parent_of_parent), do: issues, else: [:invalid_parent | issues]

    {parent_id, %{triggers: triggers, issues: Enum.reverse(issues)}}
  end

  defp uses_dependent?(group, rule), do: Enum.any?(group.traits, &(&1.id in rule.answers))

  defp issues_for_groups(groups, rules) do
    for {parent_id, rule} <- Enum.sort(rules),
        dependent_groups = Enum.filter(groups, &uses_dependent?(&1, rule)),
        dependent_groups != [],
        issue = group_issue(groups, dependent_groups, rule),
        issue != nil,
        do: %{parent_trait_id: parent_id, issue: issue}
  end

  defp group_issue(_groups, _dependent, %{issues: [_ | _]}), do: :invalid_catalog_rule

  defp group_issue(groups, dependent, %{triggers: triggers}) do
    cond do
      Enum.any?(dependent, fn group -> Enum.any?(group.traits, &(&1.id in triggers)) end) ->
        :same_group_trigger

      Enum.any?(groups, fn group ->
        not TraitGroup.anti?(group) and group.traits != [] and
            Enum.all?(group.traits, &(&1.id in triggers))
      end) ->
        nil

      true ->
        :missing_include_group
    end
  end

  defp band_issues(bands, rules) do
    for {band, position} <- Enum.with_index(bands, 1),
        issues = issues_for_groups(band.trait_groups, rules),
        issues != [] do
      %{
        band_id: Map.get(band, :id),
        target_id: Map.get(band, :target_id),
        band_position: position,
        issues: issues
      }
    end
  end

  defp result([], []), do: :ok

  defp result(catalog, bands),
    do:
      {:error,
       {:target_prerequisite_violation, %{catalog_issues: catalog, offending_bands: bands}}}

  def format_error(%{catalog_issues: catalog, offending_bands: bands}) do
    catalog =
      Enum.map(catalog, fn %{parent_trait_id: id, issues: issues} ->
        "trait ##{id}: #{Enum.map_join(issues, ", ", &describe/1)}"
      end)

    bands =
      Enum.map(bands, fn band ->
        label = if band.band_id, do: "band ##{band.band_id}", else: "band #{band.band_position}"
        label = if band.target_id, do: "target ##{band.target_id}, #{label}", else: label

        details =
          Enum.map_join(band.issues, ", ", fn %{parent_trait_id: id, issue: issue} ->
            "trait ##{id}: #{describe(issue)}"
          end)

        "#{label}: #{details}"
      end)

    "Targeting prerequisite: " <> Enum.join(catalog ++ bands, "; ")
  end

  defp describe(:no_triggers), do: "configure at least one prerequisite answer"
  defp describe(:invalid_parent), do: "the follow-on must be an active parent trait"
  defp describe({:very_personal_trigger, id}), do: "answer ##{id} is Very Personal"
  defp describe({:invalid_trigger, id}), do: "answer ##{id} is not a valid prerequisite trigger"
  defp describe(:invalid_catalog_rule), do: "the catalog prerequisite is invalid"
  defp describe(:same_group_trigger), do: "the follow-on and its trigger share a group"
  defp describe(:missing_include_group), do: "add a separate Include group with only its triggers"
end
