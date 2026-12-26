defmodule Qlarius.YouData.Traits do
  import Ecto.Query

  alias Qlarius.Accounts.User
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.TraitGroup
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.Surveys.SurveyAnswer
  alias Qlarius.YouData.Surveys.SurveyQuestion
  alias Qlarius.YouData.Surveys.SurveyQuestionSurvey
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.YouData.Traits.TraitCategory

  # TraitCategory functions

  @doc """
  Returns the list of trait categories sorted by display_order.
  """
  def list_trait_categories do
    Repo.all(
      from c in TraitCategory,
        select: %{id: c.id, name: c.name, display_order: c.display_order},
        order_by: [c.display_order, c.name]
    )
  end

  def list_trait_categories_with_traits do
    trait_query =
      from t in Trait,
        where: is_nil(t.parent_trait_id) and t.is_active == true,
        order_by: t.display_order

    Repo.all(
      from c in TraitCategory,
        order_by: [c.display_order, c.name],
        preload: [traits: ^trait_query]
    )
  end

  @doc """
  Gets a single trait_category.

  Raises `Ecto.NoResultsError` if the Trait category does not exist.
  """
  def get_trait_category!(id), do: Repo.get!(TraitCategory, id)

  @doc """
  Creates a trait_category.
  """
  def create_trait_category(attrs \\ %{}) do
    %TraitCategory{}
    |> TraitCategory.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a trait_category.
  """
  def update_trait_category(%TraitCategory{} = trait_category, attrs) do
    trait_category
    |> TraitCategory.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a trait_category.
  """
  def delete_trait_category(%TraitCategory{} = trait_category) do
    Repo.delete(trait_category)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking trait_category changes.
  """
  def change_trait_category(%TraitCategory{} = trait_category, attrs \\ %{}) do
    TraitCategory.changeset(trait_category, attrs)
  end

  # Trait functions

  @doc """
  Returns the list of traits ordered by name.
  """
  def list_traits do
    Repo.all(from t in Trait, order_by: t.name)
  end

  @doc """
  Gets a single trait.

  Raises `Ecto.NoResultsError` if the Trait does not exist.
  """
  def get_trait!(id), do: Repo.get!(Trait, id)

  @doc """
  Active opt-out child ids for the given parents, keyed by parent id.
  """
  def active_skipped_child_id_by_parent(parent_ids) when is_list(parent_ids) do
    parent_ids = Enum.uniq(parent_ids)

    if parent_ids == [] do
      %{}
    else
      Repo.all(
        from t in Trait,
          join: p in Trait,
          on: p.id == t.parent_trait_id,
          where:
            t.parent_trait_id in ^parent_ids and t.is_active == true and t.is_skipped_tag == true and
              p.skip_exempt == false,
          select: {t.parent_trait_id, t.id}
      )
      |> Map.new()
    end
  end

  def active_skipped_child(parent_id) do
    Repo.one(
      from t in Trait,
        where:
          t.parent_trait_id == ^parent_id and t.is_active == true and t.is_skipped_tag == true,
        limit: 1
    )
  end

  @doc """
  True when a multi-select save includes the opt-out child and at least one other answer.
  """
  def mixed_skip_selection?(%{input_type: "multi_select", child_traits: children}, ids)
      when is_list(children) do
    selected = ids |> List.wrap() |> Enum.map(&normalize_trait_id/1) |> Enum.reject(&is_nil/1)

    case Enum.find(children, & &1.is_skipped_tag) do
      %{id: skip_id} -> skip_id in selected and Enum.any?(selected, &(&1 != skip_id))
      _ -> false
    end
  end

  def mixed_skip_selection?(_trait, _ids), do: false

  defp normalize_trait_id(id) when is_integer(id), do: id

  defp normalize_trait_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp normalize_trait_id(_), do: nil

  def get_trait_with_full_survey_data!(id) do
    trait = Repo.get!(Trait, id)

    case trait.parent_trait_id do
      nil ->
        preloads =
          if trait.input_type == "single_select_zip" do
            [:survey_question]
          else
            active_children =
              from c in Trait,
                where: c.is_active == true,
                order_by: [asc: c.display_order, asc: c.trait_name]

            [:survey_question, child_traits: {active_children, :survey_answer}]
          end

        {:ok, trait |> Repo.preload(preloads)}

      _ ->
        {:error, :not_parent_trait}
    end
  end

  # def get_trait_with_values!(id) do
  #   Repo.get!(Trait, id)
  #   |> Repo.preload(values: from(v in TraitValue, order_by: v.display_order))
  # end

  @doc """
  Creates a trait.
  """
  def create_trait(attrs \\ %{}) do
    %Trait{}
    |> Trait.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a trait.
  """
  def update_trait(%Trait{} = trait, attrs) do
    trait
    |> Trait.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a trait.
  """
  def delete_trait(%Trait{} = trait) do
    Repo.delete(trait)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking trait changes.
  """
  def change_trait(%Trait{} = trait, attrs \\ %{}) do
    Trait.changeset(trait, attrs)
  end

  # TraitGroup functions

  @doc """
  Returns the list of trait groups with their associated traits.
  """
  def list_trait_groups do
    Repo.all(TraitGroup)
    |> Repo.preload(:traits)
  end

  def list_trait_groups_for_marketer(marketer_id),
    do: list_trait_groups_for_owner({:marketer, marketer_id})

  def list_archived_trait_groups_for_marketer(marketer_id),
    do: list_archived_trait_groups_for_owner({:marketer, marketer_id})

  def list_trait_groups_for_owner(owner) do
    from(tg in TraitGroup,
      where: is_nil(tg.deactivated_at),
      order_by: [desc: tg.id]
    )
    |> owner_filter(owner)
    |> Repo.all()
    |> Repo.preload(traits: :parent_trait)
    |> Enum.map(&add_trait_group_stats/1)
  end

  def list_archived_trait_groups_for_owner(owner) do
    from(tg in TraitGroup,
      where: not is_nil(tg.deactivated_at),
      order_by: [desc: tg.deactivated_at]
    )
    |> owner_filter(owner)
    |> Repo.all()
    |> Repo.preload(traits: :parent_trait)
    |> Enum.map(&add_trait_group_stats/1)
  end

  defp add_trait_group_stats(trait_group) do
    trait_ids = Enum.map(trait_group.traits, & &1.id)

    me_file_count =
      if trait_ids == [] do
        0
      else
        from(mf in MeFile,
          join: mft in MeFileTag,
          on: mft.me_file_id == mf.id,
          where: mft.trait_id in ^trait_ids,
          select: count(mf.id, :distinct)
        )
        |> Repo.one()
      end

    target_band_count =
      from(tbtg in Qlarius.Sponster.Campaigns.TargetBandTraitGroup,
        where: tbtg.trait_group_id == ^trait_group.id,
        select: count(tbtg.id)
      )
      |> Repo.one()

    Map.merge(trait_group, %{
      me_file_count: me_file_count,
      target_band_count: target_band_count,
      trait_count: length(trait_group.traits)
    })
  end

  @doc """
  Returns `%{trait_group_id => count}` of distinct MeFiles tagged with any
  trait in each group. Groups with no tagged MeFiles are absent from the map.

  The count means the same thing for either role: how many MeFiles hold one of
  the group's traits. For an include group that is the people it admits; for an
  Anti-Trait Group it is the people it removes. Callers label it accordingly.
  """
  def me_file_counts_for_trait_groups([]), do: %{}

  def me_file_counts_for_trait_groups(trait_group_ids) do
    from(tgt in Qlarius.Sponster.Campaigns.TraitGroupTrait,
      join: mft in MeFileTag,
      on: mft.trait_id == tgt.trait_id,
      where: tgt.trait_group_id in ^trait_group_ids,
      group_by: tgt.trait_group_id,
      select: {tgt.trait_group_id, count(mft.me_file_id, :distinct)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Gets a single trait_group.
  """
  def get_trait_group!(id) do
    Repo.get!(TraitGroup, id)
    |> Repo.preload(:traits)
  end

  @doc """
  Gets a trait_group for a specific marketer.
  """
  def get_trait_group_for_marketer!(id, marketer_id),
    do: get_trait_group_for_owner!(id, {:marketer, marketer_id})

  def get_trait_group_for_owner!(id, owner) do
    from(tg in TraitGroup, where: tg.id == ^id)
    |> owner_filter(owner)
    |> Repo.one!()
    |> Repo.preload(traits: :parent_trait)
    |> add_trait_group_stats()
  end

  defp owner_filter(query, {:marketer, id}), do: from(tg in query, where: tg.marketer_id == ^id)
  defp owner_filter(query, {:creator, id}), do: from(tg in query, where: tg.creator_id == ^id)

  @doc """
  Creates a trait_group with associated traits.
  """
  def create_trait_group(attrs \\ %{}) do
    attrs = Map.new(attrs)
    {trait_ids, attrs} = Map.pop(attrs, "trait_ids", Map.get(attrs, :trait_ids, []))
    attrs = Map.drop(attrs, [:trait_ids])
    trait_ids = Enum.map(List.wrap(trait_ids), &normalize_id/1)

    %TraitGroup{}
    |> TraitGroup.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, trait_group} ->
        add_traits_to_group(trait_group, trait_ids)
        {:ok, Repo.preload(trait_group, :traits)}

      error ->
        error
    end
  end

  @doc """
  Updates a trait_group.
  """
  def update_trait_group(%TraitGroup{} = trait_group, attrs) do
    trait_group
    |> TraitGroup.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deactivates a trait_group instead of deleting it.
  """
  def deactivate_trait_group(%TraitGroup{} = trait_group) do
    update_trait_group(trait_group, %{
      deactivated_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    })
  end

  @doc """
  Reactivates an archived trait_group.
  """
  def reactivate_trait_group(%TraitGroup{} = trait_group) do
    update_trait_group(trait_group, %{
      deactivated_at: nil
    })
  end

  @doc """
  Deletes a trait_group.
  """
  def delete_trait_group(%TraitGroup{} = trait_group) do
    Repo.delete(trait_group)
  end

  def change_trait_group(%TraitGroup{} = trait_group, attrs \\ %{}) do
    TraitGroup.changeset(trait_group, attrs)
  end

  defp add_traits_to_group(trait_group, trait_ids) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    trait_group_traits =
      Enum.map(trait_ids, fn trait_id ->
        %{
          trait_group_id: trait_group.id,
          trait_id: trait_id,
          created_at: now,
          updated_at: now
        }
      end)

    trait_group_traits
    |> Enum.chunk_every(5_000)
    |> Enum.each(fn chunk ->
      Repo.insert_all(Qlarius.Sponster.Campaigns.TraitGroupTrait, chunk)
    end)
  end

  defp normalize_id(id) when is_integer(id), do: id
  defp normalize_id(id) when is_binary(id), do: String.to_integer(id)

  @doc """
  Returns traits indexed by trait category for target-building reference.

  Hierarchy: Trait Categories (display_order asc) -> Parent traits (display_order asc)
  -> Child traits (display_order asc). Each child includes me_file_tag_count
  indicating how often the tag is used by consumers.
  """
  def traits_index_by_parent do
    child_traits_query =
      from t in Trait,
        join: p in Trait,
        on: t.parent_trait_id == p.id,
        where: not is_nil(t.parent_trait_id) and t.is_active == true,
        where: p.input_type != "single_select_zip",
        order_by: [asc: t.display_order],
        select: t

    parent_traits_query =
      from t in Trait,
        where: is_nil(t.parent_trait_id) and t.is_active == true,
        order_by: [asc: t.display_order],
        preload: [child_traits: ^child_traits_query]

    categories_with_traits =
      Repo.all(
        from c in TraitCategory,
          order_by: [asc: c.display_order, asc: c.name],
          preload: [traits: ^parent_traits_query]
      )

    parent_trait_ids =
      categories_with_traits
      |> Enum.flat_map(fn c -> Enum.map(c.traits, & &1.id) end)
      |> Enum.uniq()

    child_trait_ids =
      categories_with_traits
      |> Enum.flat_map(fn c ->
        Enum.flat_map(c.traits, fn p -> Enum.map(p.child_traits, & &1.id) end)
      end)
      |> Enum.uniq()

    trait_group_names_by_parent =
      if parent_trait_ids == [] do
        %{}
      else
        from(tg in TraitGroup,
          where: tg.parent_trait_id in ^parent_trait_ids and is_nil(tg.deactivated_at),
          select: {tg.parent_trait_id, tg.title}
        )
        |> Repo.all()
        |> Enum.group_by(fn {pid, _} -> pid end, fn {_, title} -> title end)
        |> Enum.map(fn {pid, titles} ->
          {pid, Enum.uniq(titles) |> Enum.sort() |> Enum.join(", ")}
        end)
        |> Map.new()
      end

    me_file_tag_counts =
      if child_trait_ids == [] do
        %{}
      else
        from(mft in MeFileTag,
          where: mft.trait_id in ^child_trait_ids,
          group_by: mft.trait_id,
          select: {mft.trait_id, count(mft.id)}
        )
        |> Repo.all()
        |> Map.new()
      end

    Enum.map(categories_with_traits, fn category ->
      parent_traits =
        Enum.map(category.traits, fn parent ->
          children =
            Enum.map(parent.child_traits, fn c ->
              %{
                id: c.id,
                name: c.trait_name,
                display_order: c.display_order,
                me_file_tag_count: Map.get(me_file_tag_counts, c.id, 0)
              }
            end)

          %{
            id: parent.id,
            name: parent.trait_name,
            sensitivity_score: parent.sensitivity_score,
            display_order: parent.display_order,
            trait_group_names: Map.get(trait_group_names_by_parent, parent.id, ""),
            children: children
          }
        end)

      %{
        id: category.id,
        name: category.name,
        display_order: category.display_order,
        parent_traits: parent_traits
      }
    end)
  end

  @doc """
  Same hierarchy as `traits_index_by_parent/0`, plus input type, survey texts,
  and the active surveys that present each parent.

  This is the tag list for planning targeting. It does not include conflict
  links. Use `traits_catalog_with_relationships/0` for `exclusive_child_ids`.
  """
  def traits_catalog do
    build_traits_catalog(false)
  end

  @doc """
  `traits_catalog/0` plus `exclusive_child_ids` on each parent: children that
  conflict with every other active non-skip sibling.
  """
  def traits_catalog_with_relationships do
    build_traits_catalog(true)
  end

  defp build_traits_catalog(include_relationships) do
    index = traits_index_by_parent()

    parent_ids =
      index |> Enum.flat_map(fn c -> Enum.map(c.parent_traits, & &1.id) end) |> Enum.uniq()

    child_ids =
      index
      |> Enum.flat_map(fn c ->
        Enum.flat_map(c.parent_traits, fn p -> Enum.map(p.children, & &1.id) end)
      end)
      |> Enum.uniq()

    parents =
      if parent_ids == [] do
        %{}
      else
        # has_one raises when a parent has two questions, so attach the oldest.
        questions = one_question_per_trait(parent_ids)

        from(t in Trait, where: t.id in ^parent_ids)
        |> Repo.all()
        |> Map.new(fn trait ->
          {trait.id, %{trait | survey_question: Map.get(questions, trait.id)}}
        end)
      end

    active_survey_ids_by_question = active_survey_ids_by_question(parents)

    exclusive_ids =
      if include_relationships do
        Qlarius.YouData.TraitRelationships.exclusive_ids_by_parent(parent_ids)
      else
        %{}
      end

    prerequisite_ids =
      if include_relationships do
        from(r in Qlarius.YouData.Traits.TraitRelationship,
          where: r.kind == "prerequisite" and r.trait_id in ^parent_ids,
          order_by: r.id,
          select: {r.trait_id, r.related_trait_id}
        )
        |> Repo.all()
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      else
        %{}
      end

    children =
      if child_ids == [] do
        %{}
      else
        answers = one_answer_per_trait(child_ids, parents)

        from(t in Trait, where: t.id in ^child_ids)
        |> Repo.all()
        |> Map.new(fn trait ->
          {trait.id, %{trait | survey_answer: Map.get(answers, trait.id)}}
        end)
      end

    Enum.map(index, fn category ->
      parent_traits =
        Enum.map(category.parent_traits, fn parent ->
          meta = Map.get(parents, parent.id)

          kids =
            Enum.map(parent.children, fn child ->
              cmeta = Map.get(children, child.id)

              child
              |> Map.put(:is_active, true)
              |> Map.put(:input_type, cmeta && cmeta.input_type)
              |> Map.put(:meta_1, cmeta && cmeta.meta_1)
              |> Map.put(:meta_2, cmeta && cmeta.meta_2)
              |> Map.put(:meta_3, cmeta && cmeta.meta_3)
              |> Map.put(:search_terms, (cmeta && cmeta.search_terms) || [])
              |> Map.put(:is_exclusive, cmeta && cmeta.is_exclusive)
              |> Map.put(:is_skipped_tag, cmeta && cmeta.is_skipped_tag)
              |> Map.put(:survey_answer, catalog_answer(cmeta && cmeta.survey_answer))
            end)

          parent =
            parent
            |> Map.put(:input_type, meta && meta.input_type)
            |> Map.put(:is_active, true)
            |> Map.put(:meta_1, meta && meta.meta_1)
            |> Map.put(:meta_2, meta && meta.meta_2)
            |> Map.put(:meta_3, meta && meta.meta_3)
            |> Map.put(:has_search_filter, meta && meta.has_search_filter)
            |> Map.put(:search_terms, (meta && meta.search_terms) || [])
            |> Map.put(:ideal_min_tags, meta && meta.ideal_min_tags)
            |> Map.put(:ideal_max_tags, meta && meta.ideal_max_tags)
            |> Map.put(:hard_max_tags, meta && meta.hard_max_tags)
            |> Map.put(:unripe_days, meta && meta.unripe_days)
            |> Map.put(:ripen_days, meta && meta.ripen_days)
            |> Map.put(:stale_days, meta && meta.stale_days)
            |> Map.put(:expired_days, meta && meta.expired_days)
            |> Map.put(:skip_exempt, meta && meta.skip_exempt)
            |> Map.put(:nudge_text, meta && meta.nudge_text)
            |> Map.put(:builder_headline, meta && meta.builder_headline)
            |> Map.put(:builder_enabled, meta && meta.builder_enabled)
            |> Map.put(:prerequisite_for_targeting, meta && meta.prerequisite_for_targeting)
            |> Map.put(:survey_question, catalog_question(meta && meta.survey_question))
            |> Map.put(
              :active_survey_ids,
              active_survey_ids_for(meta, active_survey_ids_by_question)
            )
            |> Map.put(:children, kids)

          if include_relationships do
            parent
            |> Map.put(:exclusive_child_ids, Map.get(exclusive_ids, parent.id, []))
            |> Map.put(:prerequisite_answer_ids, Map.get(prerequisite_ids, parent.id, []))
          else
            parent
          end
        end)

      Map.put(category, :parent_traits, parent_traits)
    end)
  end

  defp catalog_question(nil), do: nil
  defp catalog_question(question), do: %{id: question.id, text: question.text}

  defp one_question_per_trait(trait_ids) do
    from(q in SurveyQuestion, where: q.trait_id in ^trait_ids, order_by: [asc: q.id])
    |> Repo.all()
    |> Enum.reduce(%{}, fn question, acc -> Map.put_new(acc, question.trait_id, question) end)
  end

  defp one_answer_per_trait(trait_ids, parents) do
    grouped =
      from(a in SurveyAnswer,
        where: a.trait_id in ^trait_ids,
        order_by: [asc: a.display_order, asc: a.id]
      )
      |> Repo.all()
      |> Enum.group_by(& &1.trait_id)

    from(t in Trait, where: t.id in ^trait_ids, select: {t.id, t.parent_trait_id})
    |> Repo.all()
    |> Map.new(fn {trait_id, parent_id} ->
      question_id =
        case Map.get(parents, parent_id) do
          %{survey_question: %{id: id}} -> id
          _ -> nil
        end

      answers = Map.get(grouped, trait_id, [])
      chosen = Enum.find(answers, &(&1.survey_question_id == question_id)) || List.first(answers)
      {trait_id, chosen}
    end)
  end

  defp active_survey_ids_by_question(parents) when parents == %{}, do: %{}

  defp active_survey_ids_by_question(parents) do
    question_ids =
      parents
      |> Map.values()
      |> Enum.flat_map(fn
        %{survey_question: %{id: id}} -> [id]
        _ -> []
      end)

    if question_ids == [] do
      %{}
    else
      from(sqs in SurveyQuestionSurvey,
        join: s in Survey,
        on: s.id == sqs.survey_id,
        where: sqs.survey_question_id in ^question_ids and s.active == true,
        order_by: [asc: s.display_order, asc: s.id],
        select: {sqs.survey_question_id, s.id}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {question_id, survey_ids} -> {question_id, Enum.uniq(survey_ids)} end)
    end
  end

  defp active_survey_ids_for(%{survey_question: %{id: id}}, by_question) do
    Map.get(by_question, id, [])
  end

  defp active_survey_ids_for(_, _), do: []

  defp catalog_answer(nil), do: nil
  defp catalog_answer(answer), do: %{id: answer.id, text: answer.text}

  @doc """
  Returns the list of trait categories with their associated traits.
  """
  def list_categories_with_traits do
    traits_query = from t in Trait, order_by: t.display_order

    Repo.all(
      from c in TraitCategory,
        order_by: c.display_order,
        preload: [traits: ^traits_query]
    )
  end

  @doc """
  Gets all trait categories with their traits and values for a given user.
  Categories and traits are ordered by display_order.
  Only returns traits that have at least one value for the user.

  TODO this query is very slow, improve it
  """

  # def list_categories_with_user_traits(user_id) do
  #   user = Repo.get!(User, user_id) |> Repo.preload(:me_file)

  #   TraitCategory
  #   |> order_by([c], asc: c.display_order)
  #   |> preload(
  #     traits:
  #       ^{from(t in Trait,
  #          join: mft in MeFileTag,
  #          on:
  #            mft.trait_id in fragment(
  #              "SELECT id FROM trait_values WHERE parent_trait_id = ?",
  #              t.id
  #            ),
  #          where: mft.me_file_id == ^user.me_file.id,
  #          distinct: true,
  #          order_by: [asc: t.display_order]
  #        ), [values: values_for_user_query(user)]}
  #   )
  #   |> Repo.all()
  #   |> Enum.map(&filter_empty_traits/1)
  # end

  def remove_trait_from_survey(survey, trait) do
    Repo.delete_all(
      from ts in "traits_surveys",
        where: ts.survey_id == ^survey.id and ts.trait_id == ^trait.id
    )

    {:ok, survey}
  end

  @doc """
  Returns traits grouped by category that are not in the given survey.
  Only includes categories that have at least one trait not in the survey.
  Categories and traits are ordered by display_order.
  """
  def list_available_traits_by_category(survey_id) when is_binary(survey_id) do
    list_available_traits_by_category(String.to_integer(survey_id))
  end

  def list_available_traits_by_category(survey_id) when is_integer(survey_id) do
    query =
      from t in Trait,
        left_join: ts in "traits_surveys",
        on: ts.trait_id == t.id and ts.survey_id == ^survey_id,
        where: is_nil(ts.survey_id),
        order_by: t.display_order,
        preload: [:category]

    traits = Repo.all(query)

    traits
    |> Enum.group_by(& &1.category)
    |> Enum.sort_by(fn {category, _} -> category.display_order end)
  end

  @doc """
  Adds a trait to a survey.
  """
  def add_trait_to_survey(survey_id, trait_id) when is_binary(survey_id) do
    add_trait_to_survey(String.to_integer(survey_id), trait_id)
  end

  def add_trait_to_survey(survey_id, trait_id) when is_binary(trait_id) do
    add_trait_to_survey(survey_id, String.to_integer(trait_id))
  end

  def add_trait_to_survey(survey_id, trait_id)
      when is_integer(survey_id) and is_integer(trait_id) do
    Repo.insert_all("traits_surveys", [
      %{
        survey_id: survey_id,
        trait_id: trait_id,
        inserted_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second),
        updated_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      }
    ])

    {:ok, survey_id}
  end

  def create_user_trait_values(user_id, trait_id, value_ids) when is_list(value_ids) do
    user = Repo.get!(User, user_id) |> Repo.preload(:me_file)

    # Start a transaction
    Repo.transaction(fn ->
      # Delete existing tags for this trait
      delete_trait_tags(trait_id, user_id)

      # Create new tags
      value_ids
      |> Qlarius.YouData.MeFiles.prepare_child_ids(trait_id)
      |> Enum.map(fn value_id ->
        %MeFileTag{}
        |> MeFileTag.changeset(%{me_file_id: user.me_file.id, trait_id: value_id})
        |> Repo.insert!()
      end)
    end)
  end

  @doc """
  Deletes all MeFileTags for a given trait and user.
  """
  def delete_trait_tags(trait_id, user_id) do
    from(tag in MeFileTag,
      join: traitval in TraitValue,
      on: tag.trait_value_id == traitval.id,
      join: mefile in MeFile,
      on: mefile.id == tag.me_file_id,
      where: traitval.trait_id == ^trait_id and mefile.user_id == ^user_id
    )
    |> Repo.delete_all()
  end

  @doc """
  Gets the total number of traits for which the user has at least one value.
  """
  def count_traits_with_values(user_id) do
    query =
      from u in Qlarius.Accounts.User,
        where: u.id == ^user_id,
        join: mf in assoc(u, :me_file),
        join: traits in assoc(mf, :traits),
        select: count(traits.id, :distinct)

    Qlarius.Repo.one(query)
  end

  def count_me_file_tags(me_file_id) do
    MeFileTag
    |> where([mft], mft.me_file_id == ^me_file_id)
    |> select([mft], count(mft.id))
    |> Repo.one()
  end

  @doc """
  Gets a zip code trait by parent trait ID and zip code value.
  Returns the child trait matching the zip code with its metadata.
  """
  def get_zip_code_trait(parent_trait_id, zip_code) do
    Repo.one(
      from t in Trait,
        where: t.parent_trait_id == ^parent_trait_id,
        where: t.trait_name == ^zip_code,
        where: t.is_active == true and t.is_skipped_tag == false,
        select: t
    )
  end

  @doc """
  Exact zip-to-trait lookup for one parent.

  Returns every active, non-skip child whose name is in `zip_codes`, including
  types other than STANDARD. A zip with no row is absent. Callers compare the
  result to the requested list to build a missing set.
  """
  def lookup_zip_codes(_parent_trait_id, []), do: []

  def lookup_zip_codes(parent_trait_id, zip_codes) when is_list(zip_codes) do
    from(t in Trait,
      where: t.parent_trait_id == ^parent_trait_id,
      where: t.trait_name in ^zip_codes,
      where: t.is_active == true and t.is_skipped_tag == false,
      select: %{id: t.id, zip: t.trait_name, location: t.meta_1, type: t.meta_2}
    )
    |> Repo.all()
    |> Enum.sort_by(fn row ->
      {row.zip, if(row.type == "STANDARD", do: 0, else: 1), row.type || "", row.id}
    end)
  end

  @doc """
  Searches active children of a parent by title or lookup metadata.

  Matches `trait_name`, `meta_1`, `meta_2`, and `meta_3`. Used for code lists
  such as occupations, where the wearable title and the SOC code live in
  different columns. Zip search stays on `search_zip_codes/3`.
  """
  def search_children(parent_trait_id, search_term, limit \\ 50) do
    search_term = to_string(search_term) |> String.trim()

    if String.length(search_term) < 2 do
      []
    else
      pattern = "%#{search_term}%"

      Repo.all(
        from t in Trait,
          where: t.parent_trait_id == ^parent_trait_id and t.is_active == true,
          where:
            ilike(t.trait_name, ^pattern) or ilike(t.meta_1, ^pattern) or
              ilike(t.meta_2, ^pattern) or ilike(t.meta_3, ^pattern),
          order_by: [asc: t.trait_name, asc: t.id],
          limit: ^bound_lookup_limit(limit),
          select: %{
            id: t.id,
            trait_name: t.trait_name,
            meta_1: t.meta_1,
            meta_2: t.meta_2,
            meta_3: t.meta_3,
            display_order: t.display_order
          }
      )
    end
  end

  defp bound_lookup_limit(limit) when is_integer(limit) and limit > 0, do: min(limit, 200)
  defp bound_lookup_limit(_), do: 50

  @doc """
  Searches for zip code child traits by zip code prefix or city/state name.

  Only returns STANDARD type zip codes. A full 5-digit `search_term` matches
  `trait_name` exactly so the lookup can use the parent-and-name index.
  """
  def search_zip_codes(parent_trait_id, search_term, limit \\ 1000) do
    search_term = String.trim(search_term)

    cond do
      String.length(search_term) < 2 ->
        []

      exact_zip?(search_term) ->
        exact_standard_zip(parent_trait_id, search_term, limit)

      true ->
        prefix_zip_codes(parent_trait_id, search_term, limit)
    end
  end

  defp exact_zip?(term), do: String.match?(term, ~r/^\d{5}$/)

  defp exact_standard_zip(parent_trait_id, zip, limit) do
    from(t in Trait,
      where: t.parent_trait_id == ^parent_trait_id,
      where: t.trait_name == ^zip,
      where: t.is_active == true and t.is_skipped_tag == false,
      where: t.meta_2 == "STANDARD",
      order_by: [asc: t.id],
      select: %{id: t.id, zip_code: t.trait_name, location: t.meta_1}
    )
    |> apply_zip_limit(limit)
    |> Repo.all()
  end

  defp prefix_zip_codes(parent_trait_id, search_term, limit) do
    search_pattern = "%#{search_term}%"
    zip_prefix_pattern = "#{search_term}%"

    from(t in Trait,
      where: t.parent_trait_id == ^parent_trait_id,
      where: t.is_active == true and t.is_skipped_tag == false,
      where: t.meta_2 == "STANDARD",
      where:
        ilike(t.trait_name, ^zip_prefix_pattern) or
          ilike(t.meta_1, ^search_pattern),
      order_by: [
        asc:
          fragment(
            "CAST(CASE WHEN ? ~ '^[0-9]+$' THEN ? ELSE '99999' END AS INTEGER)",
            t.trait_name,
            t.trait_name
          )
      ],
      select: %{id: t.id, zip_code: t.trait_name, location: t.meta_1}
    )
    |> apply_zip_limit(limit)
    |> Repo.all()
  end

  defp apply_zip_limit(query, :all), do: query
  defp apply_zip_limit(query, limit), do: from(t in query, limit: ^limit)

  # defp filter_empty_traits(category) do
  #   %{category | traits: Enum.filter(category.traits, &(length(&1.values) > 0))}
  # end

  # @zip_code_trait_name "Home Zip Code"

  # def get_user_home_zip(%User{} = user) do
  #   query =
  #     from(tv in TraitValue,
  #       join: mf in assoc(tv, :me_files),
  #       join: trait in assoc(tv, :trait),
  #       where: mf.user_id == ^user.id,
  #       where: trait.name == @zip_code_trait_name,
  #       limit: 1,
  #       select: tv.name
  #     )

  #   Repo.one(query) || "NO ZIP"
  # end
end
