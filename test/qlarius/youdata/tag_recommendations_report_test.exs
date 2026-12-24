defmodule Qlarius.YouData.TagRecommendations.ReportTest do
  use Qlarius.DataCase, async: false

  import Qlarius.TargetingFixtures

  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.MeFiles.MeFileTagSuggestion
  alias Qlarius.YouData.TagRecommendations.{History, Report}

  test "counts topics and what became of each suggestion" do
    me_file = me_file_fixture()
    [tagged, put_off, ignored] = for _ <- 1..3, do: parent_trait_fixture()
    days_ago = &DateTime.add(DateTime.utc_now(), -&1, :day)

    History.record_shown(me_file.id, [tagged.id, put_off.id, ignored.id], "builder", days_ago.(2))
    History.snooze(me_file.id, put_off.id, "builder", days_ago.(2))
    tag_me_file!(me_file, [trait_fixture(tagged)])

    report = Report.build()
    assert report.tagging_me_files == 1
    assert report.median_topics == 1
    assert report.returned_another_day == 0
    assert report.quality_warnings == %{sampled: 1, with_warning: 0}

    assert report.suggestions == %{
             "builder" => %{shown: 3, tagged: 1, put_off: 1, abandoned: 1}
           }
  end

  test "counts what became of tags that were offered again" do
    me_file = me_file_fixture()
    [tagged, declined, waiting] = topics = for _ <- 1..3, do: parent_trait_fixture()

    for topic <- topics do
      History.not_interested(me_file.id, topic.id, "builder")
      History.record_return(me_file.id, topic.id)
    end

    tag_me_file!(me_file, [trait_fixture(tagged)])
    History.not_interested(me_file.id, declined.id, "builder")
    refute waiting.id in [tagged.id, declined.id]

    assert Report.build().second_chances == %{shown: 3, tagged: 1, declined_again: 1}
  end

  test "a suggestion from today is not called abandoned yet" do
    History.record_shown(me_file_fixture().id, [parent_trait_fixture().id], "home")
    assert Repo.aggregate(MeFileTagSuggestion, :count) == 1
    assert Report.build().suggestions == %{}
  end

  test "swapping a fresh answer is measured without saying whose" do
    ref = :telemetry_test.attach_event_handlers(self(), [[:qlarius, :tagging, :save]])
    parent = parent_trait_fixture()
    [a, b] = for _ <- 1..2, do: trait_fixture(parent)
    me_file = me_file_fixture()
    save = &MeFiles.create_replace_mefile_tags(me_file.id, parent.id, &1, 0)

    :ok = save.([a.id])
    assert_received {[:qlarius, :tagging, :save], ^ref, %{rapid_reversal: 0}, meta}
    assert meta == %{}

    :ok = save.([a.id, b.id])
    assert_received {[:qlarius, :tagging, :save], ^ref, %{rapid_reversal: 0}, _}

    :ok = save.([b.id])
    assert_received {[:qlarius, :tagging, :save], ^ref, %{rapid_reversal: 1}, _}
  end
end
