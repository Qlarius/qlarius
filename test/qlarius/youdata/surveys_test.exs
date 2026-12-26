defmodule Qlarius.YouData.SurveysTest do
  use Qlarius.DataCase, async: true

  import Qlarius.MeCPFixtures

  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.Surveys
  alias Qlarius.YouData.Surveys.{Survey, SurveyCategory, SurveyQuestion, SurveyQuestionSurvey}
  alias Qlarius.YouData.Traits.TraitRelationship

  test "counts unique applicable parents per survey and keeps saved orphans editable" do
    me_file = Repo.insert!(%MeFile{})
    other = Repo.insert!(%MeFile{})
    category = category!()
    sports = survey!(category, "Sports")
    golf_survey = survey!(category, "Golf")
    activities = insert_trait!(nil, "Activities")
    handicap = insert_trait!(nil, "Handicap")
    golf = insert_trait!(nil, "Golf", parent_trait_id: activities.id)

    skip =
      insert_trait!(nil, "Skip", parent_trait_id: handicap.id)
      |> change(is_skipped_tag: true)
      |> Repo.update!()

    prerequisite!(handicap, golf)

    activities_question = question!(sports, activities, 1)
    link!(sports, activities_question, 4)
    question!(sports, activities, 8)
    question!(sports, handicap, 2)
    question!(golf_survey, handicap, 1)

    insert_tag!(me_file, skip, "Skip")
    insert_tag!(other, golf, "Golf")

    assert %{
             categories: [%{category_stats: {0, 1, 0}, surveys: [%{survey_stats: {0, 1}}]}],
             open_survey: %{survey_stats: {0, 1}, parent_traits: parents}
           } =
             Surveys.builder_progress(me_file.id, sports.id)

    assert parents == [
             {activities.id, "Activities", 1, []},
             {handicap.id, "Handicap", 2, [{skip.id, "Skip", 1}]}
           ]

    assert %{survey_stats: {0, 0}, parent_traits: [{_, "Handicap", _, [_]}]} =
             Surveys.get_survey_with_progress!(golf_survey.id, me_file.id)

    assert [%{category_stats: {1, 3, 33}, surveys: [_, _]}] =
             Surveys.list_survey_categories_with_surveys_and_stats(other.id)

    tag = insert_tag!(me_file, golf, "Golf")

    assert %{categories: [%{category_stats: {3, 3, 100}}], open_survey: %{survey_stats: {2, 2}}} =
             Surveys.builder_progress(me_file.id, sports.id)

    assert %{survey_stats: {1, 1}} = Surveys.get_survey_with_progress!(golf_survey.id, me_file.id)

    Repo.delete!(tag)

    assert [%{surveys: [%{id: sports_id}], category_stats: {0, 1, 0}}] =
             Surveys.list_survey_categories_with_surveys_and_stats(me_file.id)

    assert sports_id == sports.id
  end

  test "the Index and open survey query counts stay fixed as surveys, questions and rules grow" do
    me_file = Repo.insert!(%MeFile{})
    category = category!()
    first = survey!(category, "First")
    trigger = insert_trait!(nil, "Activities")
    golf = insert_trait!(nil, "Golf", parent_trait_id: trigger.id)
    question!(first, trigger, 1)
    insert_tag!(me_file, golf, "Golf")

    index = fn -> Surveys.list_survey_categories_with_surveys_and_stats(me_file.id) end
    open_survey = fn -> Surveys.get_survey_with_progress!(first.id, me_file.id) end
    refresh = fn -> Surveys.builder_progress(me_file.id, first.id) end

    assert count_reads(index) == 3
    assert count_reads(open_survey) == 3
    assert count_reads(refresh) == 5

    for survey <- [first | Enum.map(1..10, &survey!(category, "Survey #{&1}"))], n <- 1..8 do
      parent = insert_trait!(nil, "Question #{n}")
      question!(survey, parent, n + 1)
      prerequisite!(parent, golf)
    end

    assert count_reads(index) == 3
    assert count_reads(open_survey) == 3
    assert count_reads(refresh) == 5
  end

  defp count_reads(fun) do
    id = make_ref()
    owner = self()

    :telemetry.attach(
      id,
      [:qlarius, :repo, :query],
      &__MODULE__.record_read/4,
      {owner, id}
    )

    try do
      fun.()
      flush_reads(id, 0)
    after
      :telemetry.detach(id)
    end
  end

  def record_read(_event, _times, %{query: "SELECT" <> _}, {owner, id}) when owner == self(),
    do: send(owner, {id, :read})

  def record_read(_event, _times, _metadata, _config), do: :ok

  defp flush_reads(id, count) do
    receive do
      {^id, :read} -> flush_reads(id, count + 1)
    after
      0 -> count
    end
  end

  defp category! do
    Repo.insert!(%SurveyCategory{
      survey_category_name: "Sports",
      display_order: 1,
      added_by: 0,
      modified_by: 0
    })
  end

  defp survey!(category, name) do
    Repo.insert!(%Survey{
      name: name,
      active: true,
      survey_category_id: category.id,
      display_order: 1,
      created_by: 0,
      updated_by: 0
    })
  end

  defp question!(survey, trait, order) do
    question =
      Repo.insert!(%SurveyQuestion{
        text: "Question about #{trait.trait_name}?",
        trait_id: trait.id,
        active: "1",
        display_order: order,
        added_by: 0,
        modified_by: 0
      })

    link!(survey, question, order)
    question
  end

  defp link!(survey, question, order) do
    Repo.insert!(%SurveyQuestionSurvey{
      survey_question_id: question.id,
      survey_id: survey.id,
      display_order: order
    })
  end

  defp prerequisite!(dependent, answer) do
    Repo.insert!(%TraitRelationship{
      kind: "prerequisite",
      trait_id: dependent.id,
      related_trait_id: answer.id
    })
  end
end
