defmodule Qlarius.YouData.TraitManager do
  import Ecto.Query, warn: false

  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.TargetPrerequisites
  alias Qlarius.YouData.TraitRelationships
  alias Qlarius.YouData.TraitAudit
  alias Qlarius.YouData.Traits.{Trait, TraitCategory}
  alias Qlarius.YouData.Surveys.{SurveyQuestion, SurveyAnswer}

  def list_parent_traits(_scope, search \\ "") do
    query =
      from t in Trait,
        where: is_nil(t.parent_trait_id),
        where: t.is_active == true,
        order_by: [asc: t.display_order, asc: t.trait_name],
        preload: [:trait_category]

    query =
      if search != "" do
        search_term = "%#{search}%"
        from t in query, where: ilike(t.trait_name, ^search_term)
      else
        query
      end

    Repo.all(query)
  end

  def get_parent_trait_with_details(_scope, id) do
    parent = Repo.get!(Trait, id) |> Repo.preload(:trait_category)
    # A parent can have more than one question (Employment Status does). The
    # has_one preload raises on that, so pick the oldest question instead.
    question = primary_survey_question(parent.id)
    parent = %{parent | survey_question: question}

    # For single_select_zip traits, only fetch the count to avoid loading 42K+ records
    if parent.input_type == "single_select_zip" do
      child_count =
        Repo.one(
          from t in Trait,
            where: t.parent_trait_id == ^parent.id and t.is_skipped_tag == false,
            select: count(t.id)
        ) || 0

      Map.merge(parent, %{
        child_traits: [],
        child_traits_count: child_count,
        skip_child: active_skipped_child(parent.id)
      })
    else
      parent =
        parent
        |> Repo.preload(
          child_traits: from(t in Trait, order_by: [asc: t.display_order, asc: t.trait_name])
        )

      answers =
        survey_answers_by_trait(Enum.map(parent.child_traits, & &1.id), question && question.id)

      children_with_stats =
        Enum.map(parent.child_traits, fn child ->
          stats = get_trait_stats(child.id)

          Map.merge(child, %{
            tags_count: stats.tags_count,
            grps_count: stats.grps_count,
            survey_answer: Map.get(answers, child.id)
          })
        end)

      Map.put(parent, :child_traits, children_with_stats)
    end
  end

  # Lowest id: the original question, stable when a parent has two.
  defp primary_survey_question(trait_id) do
    Repo.one(
      from q in SurveyQuestion,
        where: q.trait_id == ^trait_id,
        order_by: [asc: q.id],
        limit: 1
    )
  end

  # One answer per child. Prefer the parent's question, then display order.
  # Repo.one raises when a child has two answers, which is what 500s the show
  # endpoint for traits like Employment Status.
  defp survey_answers_by_trait([], _question_id), do: %{}

  defp survey_answers_by_trait(trait_ids, question_id) do
    from(a in SurveyAnswer,
      where: a.trait_id in ^trait_ids,
      order_by: [asc: a.display_order, asc: a.id]
    )
    |> Repo.all()
    |> Enum.group_by(& &1.trait_id)
    |> Map.new(fn {trait_id, answers} ->
      chosen =
        Enum.find(answers, &(&1.survey_question_id == question_id)) || List.first(answers)

      {trait_id, chosen}
    end)
  end

  def get_trait_stats(trait_id) do
    tags_count =
      Repo.one(
        from mft in "me_file_tags",
          where: mft.trait_id == ^trait_id,
          select: count(mft.id)
      ) || 0

    grps_count =
      Repo.one(
        from tgt in "trait_group_traits",
          where: tgt.trait_id == ^trait_id,
          select: count(tgt.id)
      ) || 0

    %{tags_count: tags_count, grps_count: grps_count}
  end

  def list_trait_categories(_scope) do
    Repo.all(from tc in TraitCategory, order_by: [asc: tc.display_order, asc: tc.name])
  end

  def create_parent_trait(scope, attrs, opts \\ []) do
    display_order =
      if Keyword.get(opts, :keep_display_order) && is_integer(attrs["display_order"]) do
        attrs["display_order"]
      else
        max_display_order =
          Repo.one(
            from t in Trait,
              where: is_nil(t.parent_trait_id),
              select: max(t.display_order)
          ) || 0

        max_display_order + 1
      end

    is_active =
      if Keyword.get(opts, :keep_active) && Map.has_key?(attrs, "is_active") do
        attrs["is_active"]
      else
        true
      end

    attrs =
      attrs
      |> Map.put("display_order", display_order)
      |> Map.put("is_active", is_active)
      |> Map.put("added_by", scope.true_user.id)
      |> Map.put("modified_by", scope.true_user.id)

    save_parent(scope, %Trait{}, attrs, opts)
  end

  def update_parent_trait(scope, %Trait{} = before, attrs, opts \\ []) do
    attrs = Map.put(attrs, "modified_by", scope.true_user.id)
    save_parent(scope, before, attrs, opts)
  end

  defp save_parent(scope, before, attrs, opts) do
    save = fn ->
      changeset =
        before |> Trait.changeset(attrs) |> lock_prerequisite_edits() |> check_current_score()

      with {:ok, trait} <- Repo.insert_or_update(changeset),
           :ok <- validate_targeting_change(changeset, trait),
           :ok <- TraitAudit.record_changes(before, trait, attrs),
           :ok <- sync_child_categories(scope, before, trait),
           {:ok, inserted} <- maybe_ensure_skipped_child(scope, trait, opts) do
        {:ok, %{trait | inserted_children: List.wrap(inserted)}}
      end
    end

    # Keep the audit entry atomic with the write. Bulk edits and design packs
    # already own their transaction and collect validation errors themselves.
    if Repo.in_transaction?(), do: save.(), else: Repo.transact(save)
  end

  # A LiveView may have been open since before another admin edited the score.
  # Lock the prior value until the score and its audit entry are both written.
  defp check_current_score(
         %{valid?: true, data: %{id: id} = before, changes: %{sensitivity_score: _}} = changeset
       )
       when not is_nil(id) do
    current =
      Repo.one!(
        from t in Trait, where: t.id == ^id, select: t.sensitivity_score, lock: "FOR UPDATE"
      )

    if current == before.sensitivity_score do
      changeset
    else
      Ecto.Changeset.add_error(
        changeset,
        :sensitivity_score,
        "has changed; reload the trait before editing"
      )
    end
  end

  defp check_current_score(changeset), do: changeset

  @prerequisite_fields [
    :prerequisite_for_targeting,
    :sensitivity_score,
    :is_active,
    :is_skipped_tag,
    :parent_trait_id
  ]

  defp prerequisite_change?(changeset),
    do: Enum.any?(@prerequisite_fields, &Ecto.Changeset.changed?(changeset, &1))

  defp lock_prerequisite_edits(changeset) do
    if changeset.valid? and prerequisite_change?(changeset), do: TraitRelationships.lock_catalog()
    changeset
  end

  defp validate_targeting_change(changeset, trait) do
    if prerequisite_change?(changeset) do
      case TargetPrerequisites.validate_catalog_change(trait.id) do
        :ok ->
          :ok

        {:error, reason} ->
          message = TraitRelationships.prerequisite_error_message(reason)
          {:error, Ecto.Changeset.add_error(changeset, :prerequisite_for_targeting, message)}
      end
    else
      :ok
    end
  end

  # Children keep the category they were created with unless this copies the
  # parent's new category onto them. MeFile grouping also prefers the parent.
  defp sync_child_categories(_scope, %{id: nil}, _parent), do: :ok

  defp sync_child_categories(_scope, %{trait_category_id: id}, %{trait_category_id: id}),
    do: :ok

  defp sync_child_categories(scope, _before, %Trait{} = parent) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(t in Trait, where: t.parent_trait_id == ^parent.id)
    |> Repo.update_all(
      set: [
        trait_category_id: parent.trait_category_id,
        modified_by: scope.true_user.id,
        modified_date: now
      ]
    )

    :ok
  end

  def update_child_trait(scope, %Trait{} = trait, attrs) do
    cond do
      setting_skip?(attrs) && parent_skip_exempt?(trait) ->
        {:error, reject_skip(scope, trait, attrs, "This parent does not have a skip answer.")}

      clearing_only_active_skip?(trait, attrs) ->
        {:error,
         reject_skip(scope, trait, attrs, "Choose another child as the skip answer first.")}

      true ->
        persist_child_update(scope, trait, attrs)
    end
  end

  def can_delete_trait?(%Trait{} = trait) do
    trait = Repo.preload(trait, :child_traits)

    stats = get_trait_stats(trait.id)

    children_have_associations =
      Enum.any?(trait.child_traits, fn child ->
        child_stats = get_trait_stats(child.id)
        child_stats.tags_count > 0 || child_stats.grps_count > 0
      end)

    stats.tags_count == 0 && stats.grps_count == 0 && !children_have_associations
  end

  def delete_parent_trait(_scope, %Trait{} = trait) do
    if can_delete_trait?(trait) do
      trait = Repo.preload(trait, [:child_traits, :survey_question])

      Repo.transaction(fn ->
        protect_prerequisite_triggers([trait.id | Enum.map(trait.child_traits, & &1.id)])

        if trait.survey_question do
          Repo.delete_all(
            from sa in SurveyAnswer, where: sa.survey_question_id == ^trait.survey_question.id
          )

          Repo.delete!(trait.survey_question)
        end

        Enum.each(trait.child_traits, fn child ->
          Repo.delete!(child)
        end)

        Repo.delete!(trait)
      end)
    else
      {:error, :has_associations}
    end
  end

  def delete_child_trait(_scope, %Trait{} = trait) do
    stats = get_trait_stats(trait.id)

    if stats.tags_count == 0 && stats.grps_count == 0 do
      Repo.transaction(fn ->
        protect_prerequisite_triggers([trait.id])
        Repo.delete_all(from sa in SurveyAnswer, where: sa.trait_id == ^trait.id)
        Repo.delete!(trait)
      end)
    else
      {:error, :has_associations}
    end
  end

  defp protect_prerequisite_triggers(ids) do
    TraitRelationships.lock_catalog()
    if TraitRelationships.prerequisite_trigger?(ids), do: Repo.rollback(:has_associations)
  end

  def batch_create_child_traits(scope, %Trait{} = parent_trait, names_text) do
    parent_trait = Repo.preload(parent_trait, :child_traits)

    max_display_order =
      case parent_trait.child_traits do
        [] ->
          0

        children ->
          Enum.map(children, & &1.display_order) |> Enum.max()
      end

    trait_names =
      names_text
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    results =
      trait_names
      |> Enum.with_index(1)
      |> Enum.map(fn {name, index} ->
        attrs = %{
          "trait_name" => name,
          "parent_trait_id" => parent_trait.id,
          "trait_category_id" => parent_trait.trait_category_id,
          "input_type" => parent_trait.input_type,
          "is_active" => true,
          "display_order" => max_display_order + index,
          "added_by" => scope.true_user.id,
          "modified_by" => scope.true_user.id
        }

        %Trait{}
        |> Trait.changeset(attrs)
        |> Repo.insert()
      end)

    created_count = Enum.count(results, &match?({:ok, _}, &1))
    failed_count = Enum.count(results, &match?({:error, _}, &1))

    {:ok, %{created: created_count, failed: failed_count}}
  end

  def create_survey_question(scope, %Trait{} = parent_trait, attrs) do
    parent_trait = Repo.preload(parent_trait, :child_traits)

    attrs =
      attrs
      |> Map.put("trait_id", parent_trait.id)
      |> Map.put("active", "1")
      |> Map.put("display_order", 1)
      |> Map.put("added_by", scope.true_user.id)
      |> Map.put("modified_by", scope.true_user.id)

    Repo.transaction(fn ->
      case %SurveyQuestion{}
           |> SurveyQuestion.changeset(attrs)
           |> Repo.insert() do
        {:ok, survey_question} ->
          Enum.each(parent_trait.child_traits, fn child ->
            create_survey_answer_for_child(scope, survey_question, child)
          end)

          survey_question

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  defp create_survey_answer_for_child(scope, survey_question, child_trait, text \\ nil) do
    max_display_order =
      Repo.one(
        from sa in SurveyAnswer,
          where: sa.survey_question_id == ^survey_question.id,
          select: max(sa.display_order)
      ) || 0

    attrs = %{
      "text" => text || child_trait.trait_name,
      "survey_question_id" => survey_question.id,
      "trait_id" => child_trait.id,
      "display_order" => child_trait.display_order || max_display_order + 1,
      "added_by" => scope.true_user.id,
      "modified_by" => scope.true_user.id
    }

    %SurveyAnswer{}
    |> SurveyAnswer.changeset(attrs)
    |> Repo.insert()
  end

  def update_survey_question(scope, %SurveyQuestion{} = question, attrs) do
    attrs = Map.put(attrs, "modified_by", scope.true_user.id)

    question
    |> SurveyQuestion.changeset(attrs)
    |> Repo.update()
  end

  def create_survey_answers_for_missing_children(scope, %Trait{} = parent_trait) do
    parent_trait = Repo.preload(parent_trait, [:survey_question, :child_traits])

    if parent_trait.survey_question do
      existing_answer_trait_ids =
        Repo.all(
          from sa in SurveyAnswer,
            where: sa.survey_question_id == ^parent_trait.survey_question.id,
            select: sa.trait_id
        )

      children_without_answers =
        Enum.reject(parent_trait.child_traits, fn child ->
          child.id in existing_answer_trait_ids
        end)

      created_count =
        Enum.reduce(children_without_answers, 0, fn child, acc ->
          case create_survey_answer_for_child(scope, parent_trait.survey_question, child) do
            {:ok, _} -> acc + 1
            {:error, _} -> acc
          end
        end)

      {:ok, created_count}
    else
      {:error, :no_survey_question}
    end
  end

  def get_survey_answer!(_scope, id) do
    Repo.get!(SurveyAnswer, id)
    |> Repo.preload(survey_question: [trait: :child_traits])
  end

  def update_survey_answer(scope, %SurveyAnswer{} = answer, attrs) do
    attrs = Map.put(attrs, "modified_by", scope.true_user.id)

    answer
    |> SurveyAnswer.changeset(attrs)
    |> Repo.update()
  end

  def get_child_trait!(_scope, id) do
    Repo.get!(Trait, id)
  end

  def restripe_child_display_order(scope, %Trait{} = parent_trait) do
    parent_trait = Repo.preload(parent_trait, :child_traits)

    sorted_children =
      parent_trait.child_traits
      |> Enum.sort_by(&{&1.display_order, &1.trait_name})

    Repo.transaction(fn ->
      sorted_children
      |> Enum.with_index(1)
      |> Enum.each(fn {child, new_order} ->
        child
        |> Ecto.Changeset.change(%{
          display_order: new_order,
          modified_by: scope.true_user.id
        })
        |> Repo.update!()
      end)
    end)
  end

  def restripe_child_display_order_alphabetically(scope, %Trait{} = parent_trait) do
    parent_trait = Repo.preload(parent_trait, :child_traits)

    sorted_children =
      parent_trait.child_traits
      |> Enum.sort_by(&String.downcase(&1.trait_name))

    Repo.transaction(fn ->
      sorted_children
      |> Enum.with_index(1)
      |> Enum.each(fn {child, new_order} ->
        child
        |> Ecto.Changeset.change(%{
          display_order: new_order,
          modified_by: scope.true_user.id
        })
        |> Repo.update!()
      end)
    end)
  end

  def fetch_trait(_scope, id) do
    case Repo.get(Trait, id) do
      nil -> {:error, :not_found}
      trait -> {:ok, trait}
    end
  end

  def list_parents(_scope, opts) do
    search = opts |> Keyword.get(:q, "") |> to_string()

    query =
      from t in Trait,
        where: is_nil(t.parent_trait_id),
        order_by: [asc: t.display_order, asc: t.trait_name],
        preload: [:trait_category]

    query =
      if Keyword.get(opts, :include_inactive) do
        query
      else
        from t in query, where: t.is_active == true
      end

    query =
      case Keyword.get(opts, :category_id) do
        nil -> query
        id -> from t in query, where: t.trait_category_id == ^id
      end

    query =
      if search == "" do
        query
      else
        from t in query, where: ilike(t.trait_name, ^"%#{search}%")
      end

    Repo.all(query)
  end

  def with_sensitivity_scores(_scope, []), do: []

  def with_sensitivity_scores(_scope, results) do
    ids = Enum.map(results, & &1.trait_id)

    scores =
      from(t in Trait, where: t.id in ^ids, select: {t.id, t.sensitivity_score})
      |> Repo.all()
      |> Map.new()

    Enum.map(results, &Map.put(&1, :sensitivity_score, scores[&1.trait_id]))
  end

  def create_trait_category(scope, attrs) do
    attrs =
      if attrs["display_order"] in [nil, ""] do
        max_order = Repo.one(from c in TraitCategory, select: max(c.display_order)) || 0
        Map.put(attrs, "display_order", max_order + 1)
      else
        attrs
      end

    %TraitCategory{}
    |> TraitCategory.changeset(attrs)
    |> Ecto.Changeset.put_change(:added_by, scope.true_user.id)
    |> Ecto.Changeset.put_change(:modified_by, scope.true_user.id)
    |> Repo.insert()
  end

  def update_trait_category(scope, %TraitCategory{} = category, attrs) do
    category
    |> TraitCategory.changeset(Map.take(attrs, ["name", "display_order"]))
    |> Ecto.Changeset.put_change(:modified_by, scope.true_user.id)
    |> Repo.update()
  end

  def get_trait_category(_scope, id) do
    case Repo.get(TraitCategory, id) do
      nil -> {:error, :not_found}
      category -> {:ok, category}
    end
  end

  def create_child_trait(scope, %Trait{} = parent, attrs) do
    if parent.parent_trait_id do
      {:error, :child_under_child}
    else
      max_order =
        Repo.one(
          from t in Trait,
            where: t.parent_trait_id == ^parent.id,
            select: max(t.display_order)
        ) || 0

      order =
        if is_integer(attrs["display_order"]), do: attrs["display_order"], else: max_order + 1

      child_attrs =
        %{
          "trait_name" => attrs["trait_name"],
          "parent_trait_id" => parent.id,
          "trait_category_id" => parent.trait_category_id,
          "input_type" => parent.input_type,
          "is_active" => Map.get(attrs, "is_active", true),
          "is_skipped_tag" => skipped_tag?(attrs["is_skipped_tag"]),
          "is_exclusive" =>
            truthy_flag?(attrs["is_exclusive"]) or skipped_tag?(attrs["is_skipped_tag"]),
          "display_order" => order,
          "added_by" => scope.true_user.id,
          "modified_by" => scope.true_user.id
        }
        |> put_present_meta(attrs)
        |> Map.merge(Map.take(attrs, ["search_terms", "sensitivity_score"]))

      changeset = Trait.changeset(%Trait{}, child_attrs)

      if changeset.valid? && child_attrs["is_skipped_tag"] do
        clear_other_skip_flags(scope, parent.id, nil)
      end

      changeset
      |> Repo.insert()
      |> tap(fn
        {:ok, child} -> TraitAudit.record_changes(%Trait{}, child, child_attrs)
        _ -> :ok
      end)
    end
  end

  def deactivate_trait(scope, %Trait{} = trait) do
    update_parent_trait(scope, trait, %{"is_active" => false})
  end

  def ensure_survey_question(scope, %Trait{} = parent, text) when is_binary(text) do
    parent = Repo.preload(parent, :survey_question)

    if parent.survey_question do
      update_survey_question(scope, parent.survey_question, %{"text" => text})
    else
      create_survey_question(scope, parent, %{"text" => text})
    end
  end

  def ensure_survey_answer(scope, %SurveyQuestion{} = question, %Trait{} = child, text) do
    text = if is_binary(text) and String.trim(text) != "", do: text, else: child.trait_name

    case Repo.get_by(SurveyAnswer, survey_question_id: question.id, trait_id: child.id) do
      nil ->
        create_survey_answer_for_child(scope, question, child, text)

      answer ->
        update_survey_answer(scope, answer, %{
          "text" => text,
          "display_order" => child.display_order
        })
    end
  end

  defp put_present_meta(attrs, source) do
    Enum.reduce(["meta_1", "meta_2", "meta_3"], attrs, fn key, acc ->
      if Map.has_key?(source, key), do: Map.put(acc, key, source[key]), else: acc
    end)
  end

  @skip_label "Prefer not to say"

  @doc """
  Inserts the opt-out child when this parent has no active `is_skipped_tag` child.

  The label is insert-time copy. This does not search for an existing name.
  A `skip_exempt` parent, including Home Zip, is left alone. A zip parent that
  is not exempt, such as Work Zip, gets the same skip child as any other trait.
  """
  def ensure_skipped_child(scope, %Trait{} = parent) do
    parent = Repo.preload(parent, :survey_question)

    cond do
      parent.skip_exempt ->
        {:ok, nil}

      not is_nil(parent.parent_trait_id) ->
        {:ok, nil}

      parent.is_active == false ->
        {:ok, nil}

      true ->
        case active_skipped_child(parent.id) do
          %Trait{} = _child ->
            {:ok, nil}

          nil ->
            case create_child_trait(scope, parent, %{
                   "trait_name" => @skip_label,
                   "is_skipped_tag" => true,
                   "is_active" => true
                 }) do
              {:ok, child} ->
                if parent.survey_question do
                  ensure_survey_answer(scope, parent.survey_question, child, child.trait_name)
                end

                {:ok, child}

              error ->
                error
            end
        end
    end
  end

  defp maybe_ensure_skipped_child(scope, trait, opts) do
    if Keyword.get(opts, :ensure_skip, true) do
      ensure_skipped_child(scope, trait)
    else
      {:ok, nil}
    end
  end

  defp active_skipped_child(parent_id) do
    Repo.one(
      from t in Trait,
        where:
          t.parent_trait_id == ^parent_id and t.is_active == true and t.is_skipped_tag == true,
        limit: 1
    )
  end

  defp persist_child_update(scope, trait, attrs) do
    result =
      Repo.transaction(fn ->
        attrs = Map.put(attrs, "modified_by", scope.true_user.id)
        changeset = trait |> Trait.changeset(attrs) |> lock_prerequisite_edits()

        if setting_skip?(attrs) && trait.parent_trait_id do
          clear_other_skip_flags(scope, trait.parent_trait_id, trait.id)
        end

        with {:ok, updated} <- Repo.update(changeset),
             :ok <- validate_targeting_change(changeset, updated) do
          TraitAudit.record_changes(trait, updated, attrs)
          updated
        else
          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    case result do
      {:ok, trait} -> {:ok, trait}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, changeset}
      {:error, reason} -> {:error, reason}
    end
  end

  defp reject_skip(scope, trait, attrs, message) do
    attrs =
      attrs
      |> Map.put("modified_by", scope.true_user.id)
      |> Map.put("is_skipped_tag", trait.is_skipped_tag)

    trait
    |> Trait.changeset(attrs)
    |> Ecto.Changeset.add_error(:is_skipped_tag, message)
    |> Map.put(:action, :validate)
  end

  defp setting_skip?(attrs) do
    Map.has_key?(attrs, "is_skipped_tag") && skipped_tag?(attrs["is_skipped_tag"])
  end

  defp clearing_skip?(attrs) do
    Map.has_key?(attrs, "is_skipped_tag") && not skipped_tag?(attrs["is_skipped_tag"])
  end

  defp clearing_only_active_skip?(%Trait{parent_trait_id: parent_id} = trait, attrs)
       when is_integer(parent_id) do
    clearing_skip?(attrs) && trait.is_skipped_tag && trait.is_active &&
      case active_skipped_child(parent_id) do
        %Trait{id: id} -> id == trait.id
        _ -> false
      end
  end

  defp clearing_only_active_skip?(_, _), do: false

  defp parent_skip_exempt?(%Trait{parent_trait_id: nil}), do: false

  defp parent_skip_exempt?(%Trait{parent_trait_id: parent_id}) do
    Repo.exists?(from t in Trait, where: t.id == ^parent_id and t.skip_exempt == true)
  end

  defp clear_other_skip_flags(scope, parent_id, except_id) do
    query =
      from t in Trait,
        where: t.parent_trait_id == ^parent_id and t.is_skipped_tag == true

    query =
      if except_id do
        from t in query, where: t.id != ^except_id
      else
        query
      end

    Repo.update_all(query, set: [is_skipped_tag: false, modified_by: scope.true_user.id])
  end

  defp skipped_tag?(value), do: value in [true, "true", "1", 1]

  defp truthy_flag?(value), do: value in [true, "true", "1", 1]

  def restripe_active_children(scope, %Trait{} = parent) do
    children =
      Repo.all(
        from t in Trait,
          where: t.parent_trait_id == ^parent.id and t.is_active == true,
          order_by: [asc: t.display_order, asc: t.trait_name, asc: t.id]
      )

    Repo.transaction(fn ->
      children
      |> Enum.with_index(1)
      |> Enum.each(fn {child, order} ->
        child
        |> Ecto.Changeset.change(%{display_order: order, modified_by: scope.true_user.id})
        |> Repo.update!()

        Repo.update_all(
          from(sa in SurveyAnswer, where: sa.trait_id == ^child.id),
          set: [display_order: order, modified_by: scope.true_user.id]
        )
      end)
    end)
  end
end
