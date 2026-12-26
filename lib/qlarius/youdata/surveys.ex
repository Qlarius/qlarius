defmodule Qlarius.YouData.Surveys do
  import Ecto.Query, warn: false
  alias Qlarius.Repo

  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.Surveys.SurveyCategory
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.Surveys.SurveyQuestion
  alias Qlarius.YouData.Surveys.SurveyQuestionSurvey
  alias Qlarius.YouData.Surveys.SurveyAnswer
  alias Qlarius.YouData.TraitApplicability
  alias Qlarius.YouData.Traits.Trait

  # Surveyed traits

  @doc """
  Query of the trait ids consumers can answer: their survey question sits in at
  least one active survey. A trait whose question is in no active survey is
  "orphaned" and counts as inactive (e.g. for MeCP suggestions). Survey
  questions attach to effective (parent) traits.
  """
  def surveyed_trait_ids_query do
    from sq in SurveyQuestion,
      join: sqs in "survey_question_surveys",
      on: sqs.survey_question_id == sq.id,
      join: s in Survey,
      on: s.id == sqs.survey_id,
      where: s.active == true,
      select: sq.trait_id,
      distinct: true
  end

  @doc "Whether a trait's survey question is in at least one active survey."
  def surveyed_trait?(trait_id) do
    # First binding is the survey question
    Repo.exists?(from sq in surveyed_trait_ids_query(), where: sq.trait_id == ^trait_id)
  end

  # Survey Category functions

  def list_survey_categories do
    Repo.all(from c in SurveyCategory, order_by: c.display_order)
  end

  def list_survey_categories_with_surveys do
    surveys_query = from(s in Survey, order_by: s.display_order)

    Repo.all(
      from c in SurveyCategory, order_by: c.display_order, preload: [surveys: ^surveys_query]
    )
  end

  def list_survey_categories_with_surveys_and_stats(me_file_id) do
    builder_progress(me_file_id, nil).categories
  end

  # When a tag changes, the Index and open survey can share the same progress read.
  def builder_progress(me_file_id, open_survey_id) do
    rows =
      me_file_id
      |> progress_query()
      |> Repo.all()
      |> Enum.group_by(& &1.survey_id)

    categories =
      list_survey_categories_with_surveys()
      |> Enum.map(&add_category_progress(&1, rows))
      |> Enum.reject(&(&1.surveys == []))

    open_survey =
      if open_survey_id do
        survey = Repo.get!(Survey, open_survey_id)
        survey_with_progress(survey, Map.get(rows, survey.id, []), me_file_id)
      end

    %{categories: categories, open_survey: open_survey}
  end

  def get_survey_with_progress!(survey_id, me_file_id) do
    survey = Repo.get!(Survey, survey_id)
    rows = me_file_id |> progress_query(survey.id) |> Repo.all()
    survey_with_progress(survey, rows, me_file_id)
  end

  defp survey_with_progress(survey, rows, me_file_id) do
    {trait_ids, stats} = summarize_progress(rows)
    visible = Enum.filter(rows, &(&1.applicable? or &1.answered?))
    tags = saved_survey_tags(me_file_id, Enum.map(visible, & &1.parent_id))

    parent_traits =
      visible
      |> Enum.sort_by(&{&1.display_order, &1.name, &1.parent_id})
      |> Enum.map(fn row ->
        {row.parent_id, row.name, row.display_order, Map.get(tags, row.parent_id, [])}
      end)

    %{
      id: survey.id,
      name: survey.name,
      parent_traits: parent_traits,
      trait_ids: trait_ids,
      survey_stats: stats
    }
  end

  defp add_category_progress(category, rows) do
    surveys =
      for survey <- category.surveys,
          {trait_ids, {_answered, total} = stats} <-
            [summarize_progress(Map.get(rows, survey.id, []))],
          total > 0 do
        Map.merge(survey, %{trait_ids: trait_ids, survey_stats: stats})
      end

    {answered_total, question_total} =
      Enum.reduce(surveys, {0, 0}, fn %{survey_stats: {answered, total}}, {a, t} ->
        {a + answered, t + total}
      end)

    percent_complete =
      if question_total == 0, do: 0, else: div(answered_total * 100, question_total)

    category
    |> Map.put(:surveys, surveys)
    |> Map.put(:category_stats, {answered_total, question_total, percent_complete})
  end

  defp summarize_progress(rows) do
    applicable = Enum.filter(rows, & &1.applicable?)

    {Enum.map(applicable, & &1.parent_id),
     {Enum.count(applicable, & &1.answered?), length(applicable)}}
  end

  defp progress_query(me_file_id, survey_id \\ nil) do
    membership =
      from link in SurveyQuestionSurvey,
        join: question in SurveyQuestion,
        on: question.id == link.survey_question_id,
        group_by: [link.survey_id, question.trait_id],
        select: %{
          survey_id: link.survey_id,
          parent_id: question.trait_id,
          display_order: min(link.display_order)
        }

    membership =
      if survey_id,
        do: where(membership, [link], link.survey_id == ^survey_id),
        else: membership

    saved_parents =
      from tag in MeFileTag,
        join: trait in Trait,
        on: trait.id == tag.trait_id,
        where: tag.me_file_id == ^me_file_id,
        distinct: true,
        select: %{parent_id: coalesce(trait.parent_trait_id, trait.id)}

    applicable = TraitApplicability.predicate(me_file_id)

    from member in subquery(membership),
      join: parent in Trait,
      as: :applicable_parent,
      on: parent.id == member.parent_id and is_nil(parent.parent_trait_id),
      left_join: saved in subquery(saved_parents),
      on: saved.parent_id == parent.id,
      select: %{
        survey_id: member.survey_id,
        parent_id: member.parent_id,
        display_order: member.display_order,
        name: parent.trait_name,
        answered?: not is_nil(saved.parent_id)
      },
      select_merge: ^%{applicable?: applicable}
  end

  defp saved_survey_tags(_me_file_id, []), do: %{}

  defp saved_survey_tags(me_file_id, parent_ids) do
    from(tag in MeFileTag,
      join: trait in Trait,
      on: trait.id == tag.trait_id,
      where:
        tag.me_file_id == ^me_file_id and coalesce(trait.parent_trait_id, trait.id) in ^parent_ids,
      select:
        {coalesce(trait.parent_trait_id, trait.id),
         {trait.id,
          fragment(
            "CASE WHEN ? IS NULL THEN ? ELSE ? END",
            trait.parent_trait_id,
            tag.tag_value,
            trait.trait_name
          ), trait.display_order}}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, tags} ->
      {id, Enum.sort_by(tags, fn {_, name, order} -> {order, name} end)}
    end)
  end

  def list_survey_answers do
    Repo.all(from a in SurveyAnswer, order_by: a.display_order)
  end

  def get_survey_category!(id), do: Repo.get!(SurveyCategory, id)

  def create_survey_category(attrs \\ %{}) do
    %SurveyCategory{}
    |> SurveyCategory.changeset(attrs)
    |> Repo.insert()
  end

  def update_survey_category(%SurveyCategory{} = survey_category, attrs) do
    survey_category
    |> SurveyCategory.changeset(attrs)
    |> Repo.update()
  end

  def delete_survey_category(%SurveyCategory{} = survey_category) do
    Repo.delete(survey_category)
  end

  def change_survey_category(%SurveyCategory{} = survey_category, attrs \\ %{}) do
    SurveyCategory.changeset(survey_category, attrs)
  end

  # Survey functions

  def list_surveys do
    Repo.all(from s in Survey, order_by: s.display_order, preload: :category)
  end

  def list_surveys_by_category do
    # Using child_traits instead of non-existent TraitValue module
    # Traits with parent_trait_id are the "values" for traits without parent_trait_id
    traits_query =
      from t in Trait,
        where: is_nil(t.parent_trait_id),
        order_by: t.display_order,
        preload: [child_traits: ^from(ct in Trait, order_by: ct.display_order)]

    surveys_query = from s in Survey, order_by: s.display_order, preload: [traits: ^traits_query]

    query =
      from c in SurveyCategory,
        order_by: c.display_order,
        preload: [surveys: ^surveys_query]

    Repo.all(query)
  end

  def get_survey!(id) do
    Repo.get!(Survey, id)
    |> Repo.preload([
      :survey_category,
      survey_questions: [:trait]
    ])
  end

  def create_survey(attrs \\ %{}) do
    %Survey{}
    |> Survey.changeset(attrs)
    |> Repo.insert()
  end

  def update_survey(%Survey{} = survey, attrs) do
    survey
    |> Survey.changeset(attrs)
    |> Repo.update()
  end

  def delete_survey(%Survey{} = survey) do
    Repo.delete(survey)
  end

  def change_survey(%Survey{} = survey, attrs \\ %{}) do
    Survey.changeset(survey, attrs)
  end

  def parent_traits_for_survey_ordered(survey_id) do
    from(sqs in "survey_question_surveys",
      join: sq in SurveyQuestion,
      on: sq.id == sqs.survey_question_id,
      join: t in Trait,
      on: t.id == sq.trait_id,
      where: sqs.survey_id == ^survey_id,
      select: {t.id, t.trait_name, sqs.display_order},
      order_by: sqs.display_order
    )
    |> Repo.all()
    |> Enum.uniq_by(fn {id, _name, _sqs_order} -> id end)
    |> Enum.sort_by(fn {_id, _name, display_order} -> display_order end)
  end
end
