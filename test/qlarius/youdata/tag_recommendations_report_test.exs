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
    [tagged, skipped, _waiting] = topics = for _ <- 1..3, do: parent_trait_fixture()
    History.record_shown(me_file.id, Enum.map(topics, & &1.id), "builder")
    for topic <- topics, do: History.record_return(me_file.id, topic.id)

    tag_me_file!(me_file, [trait_fixture(tagged), skip_fixture(skipped)])
    assert Report.build().second_chances == %{shown: 3, tagged: 1, skipped_again: 1}
  end

  test "a skip counts as put off, not as tagged" do
    me_file = me_file_fixture()
    topic = parent_trait_fixture()
    two_days_ago = DateTime.add(DateTime.utc_now(), -2, :day)
    History.record_shown(me_file.id, [topic.id], "builder", two_days_ago)
    tag_me_file!(me_file, [skip_fixture(topic)])

    assert Report.build().suggestions == %{
             "builder" => %{shown: 1, tagged: 0, put_off: 1, abandoned: 0}
           }
  end

  defp skip_fixture(parent),
    do: parent |> trait_fixture() |> Ecto.Changeset.change(is_skipped_tag: true) |> Repo.update!()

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
