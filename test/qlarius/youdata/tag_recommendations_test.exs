defmodule Qlarius.YouData.TagRecommendationsTest do
  # Other suites move the shared trait id sequence, and these add many traits.
  use Qlarius.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts.{Acknowledgements, User}
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.{MeFile, MeFileTag, MeFileTagSuggestion}
  alias Qlarius.YouData.TagRecommendations
  alias Qlarius.YouData.TagRecommendations.{History, Pause, Trust}
  alias Qlarius.YouData.Traits.TraitRelationship

  setup do
    user = Repo.insert!(%User{alias: "rec_#{System.unique_integer([:positive])}", role: "user"})
    me_file = Repo.insert!(%MeFile{user_id: user.id})
    %{user: user, me_file: me_file, category: insert_category!("Transport")}
  end

  defp topic!(category, name, attrs \\ %{}) do
    category
    |> insert_trait!(name)
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
    |> survey_trait!()
  end

  defp option!(parent, name, attrs \\ %{}) do
    nil
    |> insert_trait!(name, parent_trait_id: parent.id)
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
  end

  defp ids(me_file, opts \\ []) do
    me_file.id
    |> TagRecommendations.suggestions(Keyword.put_new(opts, :limit, :all))
    |> Enum.map(& &1.id)
  end

  defp relate!(from, to, kind) do
    Repo.insert!(%TraitRelationship{trait_id: from.id, related_trait_id: to.id, kind: kind})
  end

  defp related?(me_file, trait, opts \\ []) do
    me_file.id
    |> TagRecommendations.candidates(opts)
    |> Enum.find_value(fn row -> row.id == trait.id and row.related? end)
  end

  describe "suggestions/2" do
    test "a Very personal prerequisite is private to Guided", %{
      me_file: me_file,
      category: category
    } do
      identity = topic!(category, "Identity", %{sensitivity_score: 2})
      answer = option!(identity, "Identity answer")
      follow_on = topic!(category, "Clothing size")
      relate!(follow_on, answer, "prerequisite")

      refute follow_on.id in ids(me_file, private_builder: true)
      insert_tag!(me_file, answer, answer.trait_name)

      assert follow_on.id in ids(me_file, private_builder: true)
      refute follow_on.id in ids(me_file)
      refute follow_on.id in ids(me_file, private_builder: true, grant: %{scope: %{}})
    end

    test "leaves out answered, skipped, inactive, orphaned, sensitive and unanswerable traits",
         %{me_file: me_file, category: category} do
      open = topic!(category, "Commute")
      answered = topic!(category, "Car")
      skipped = topic!(category, "Bike")
      inactive = topic!(category, "Horse", %{is_active: false})
      personal = topic!(category, "Tickets", %{sensitivity_score: 1})
      no_options = topic!(category, "Bus", %{input_type: "single_select"})
      disabled = topic!(category, "Ferry", %{builder_enabled: false})
      orphan = insert_trait!(category, "Zeppelin")

      insert_tag!(me_file, option!(answered, "Yes"), "Yes")
      insert_tag!(me_file, option!(skipped, "Skip", %{is_skipped_tag: true}), "Skip")

      ids = ids(me_file)

      assert open.id in ids

      for trait <- [answered, skipped, inactive, personal, no_options, disabled, orphan] do
        refute trait.id in ids
      end
    end

    test "returns nothing about demand, targeting or scores",
         %{me_file: me_file, category: category} do
      topic!(category, "Commute")
      [suggestion | _] = TagRecommendations.suggestions(me_file.id)

      assert suggestion |> Map.keys() |> Enum.sort() ==
               ~w(category category_id id name prompt reason returning? sensitivity skippable? url)a
    end

    test "prefers the Builder headline, then the question without markup, then the name",
         %{me_file: me_file, category: category} do
      headline = topic!(category, "Commute", %{builder_headline: "How do you get around?"})

      question =
        category |> insert_trait!("Car") |> survey_trait!("<b>Do you</b> own a car&nbsp;?")

      blank = category |> insert_trait!("Bike") |> survey_trait!("<p> </p>")

      prompts = me_file.id |> TagRecommendations.suggestions() |> Map.new(&{&1.id, &1.prompt})

      assert prompts[headline.id] == "How do you get around?"
      assert prompts[question.id] == "Do you own a car?"
      assert prompts[blank.id] == "Bike"
    end

    test "a card without a headline drops form directions from its question",
         %{me_file: me_file, category: category} do
      cases = [
        {"What cards do you use?<br>(Select all that apply.)", "What cards do you use?"},
        {"Describe your trip. (Select all that apply, then click \"Add\" below.)",
         "Describe your trip."},
        {"Any allergies?Check all that apply.", "Any allergies?"},
        {"Next time, you will…(Select one.)", "Next time, you will…"},
        {"How tall are you (rounded to an inch)?", "How tall are you (rounded to an inch)?"},
        {"Select all with which you identify.", "Select all with which you identify."},
        {"(Select one.)", "Topic 6"}
      ]

      expected =
        for {{text, card}, n} <- Enum.with_index(cases), into: %{} do
          {(category |> insert_trait!("Topic #{n}") |> survey_trait!(text)).id, card}
        end

      prompts = me_file.id |> TagRecommendations.suggestions() |> Map.new(&{&1.id, &1.prompt})
      assert Map.take(prompts, Map.keys(expected)) == expected
    end

    test "cards come from different categories first, then repeats fill the set", %{
      me_file: me_file,
      category: category
    } do
      for n <- 1..4, do: topic!(category, "Transport #{n}")
      food = insert_category!("Food")
      topic!(food, "Lunch")

      cards = me_file.id |> TagRecommendations.suggestions() |> TagRecommendations.pick_cards()
      categories = Enum.map(cards, & &1.category_id)

      assert length(cards) == 3
      assert cards |> Enum.uniq_by(& &1.id) |> length() == 3
      assert categories |> Enum.take(2) |> Enum.sort() == Enum.sort([category.id, food.id])
    end

    test "a grant's scope applies", %{me_file: me_file, category: category} do
      inside = topic!(category, "Commute")
      outside = topic!(insert_category!("Food"), "Lunch")
      grant = %{scope: %{"category_ids" => [category.id]}}

      assert inside.id in ids(me_file, grant: grant)
      refute outside.id in ids(me_file, grant: grant)
    end
  end

  describe "sensitive tags" do
    setup %{category: category} do
      %{
        personal: topic!(insert_category!("Money"), "Income", %{sensitivity_score: 1}),
        private: topic!(insert_category!("Beliefs"), "Faith", %{sensitivity_score: 2}),
        everyday: for(n <- 1..6, do: topic!(category, "Everyday #{n}"))
      }
    end

    defp builder_ids(me_file),
      do: ids(me_file, sensitivity: Trust.builder_level(me_file.id))

    defp accept!(me_file, user) do
      {:ok, _} = Acknowledgements.record_acceptance(me_file.id, user.id, "me_file_builder")
    end

    defp earn!(me_file, category, tags, days) do
      for n <- 1..tags do
        topic = topic!(category, "Tagged #{n}")
        insert_tag!(me_file, option!(topic, "Yes"), "Yes")
      end

      joined = NaiveDateTime.utc_now() |> NaiveDateTime.add(-days, :day)
      Repo.update_all(from(m in MeFile, where: m.id == ^me_file.id), set: [created_at: joined])
    end

    test "accepting alone opens nothing: tags and days are both needed", ctx do
      accept!(ctx.me_file, ctx.user)
      refute ctx.personal.id in builder_ids(ctx.me_file)

      earn!(ctx.me_file, ctx.category, 10, 2)
      assert Trust.earned_level(ctx.me_file.id) == 0
      refute ctx.personal.id in builder_ids(ctx.me_file)

      soon = DateTime.add(DateTime.utc_now(), 2, :day)
      assert Trust.earned_level(ctx.me_file.id, soon) == 1
    end

    test "skips do not count", ctx do
      earn!(ctx.me_file, ctx.category, 9, 90)
      topic = topic!(ctx.category, "Passed over")
      insert_tag!(ctx.me_file, option!(topic, "Skip", %{is_skipped_tag: true}), "Skip")
      assert Trust.earned_level(ctx.me_file.id) == 0
    end

    test "Builder suggests Personal tags once earned; Qai waits for acceptance", ctx do
      earn!(ctx.me_file, ctx.category, 10, 3)
      {:ok, _} = Acknowledgements.record_notice(ctx.me_file.id, ctx.user.id, "connect")

      assert ctx.personal.id in builder_ids(ctx.me_file)
      refute ctx.personal.id in ids(ctx.me_file)

      accept!(ctx.me_file, ctx.user)
      assert ctx.personal.id in ids(ctx.me_file)
      refute ctx.private.id in builder_ids(ctx.me_file)
    end

    test "Very personal tags need acceptance and history, and stay in Builder", ctx do
      earn!(ctx.me_file, ctx.category, 25, 14)
      refute ctx.private.id in builder_ids(ctx.me_file)

      accept!(ctx.me_file, ctx.user)
      assert ctx.private.id in builder_ids(ctx.me_file)
      refute ctx.private.id in ids(ctx.me_file)
      refute Trust.very_personal_included?(ctx.me_file.id)

      Trust.include_very_personal(ctx.me_file.id)
      assert Trust.very_personal_included?(ctx.me_file.id)

      Trust.leave_out_very_personal(ctx.me_file.id)
      refute Trust.very_personal_included?(ctx.me_file.id)
      refute ctx.private.id in builder_ids(ctx.me_file)
      assert ctx.personal.id in builder_ids(ctx.me_file)
    end

    test "Not now rests Very personal tags for a month, then six", ctx do
      earn!(ctx.me_file, ctx.category, 25, 14)
      accept!(ctx.me_file, ctx.user)
      now = DateTime.utc_now()
      level = fn days -> Trust.builder_level(ctx.me_file.id, DateTime.add(now, days, :day)) end

      Trust.put_off_very_personal(ctx.me_file.id, now)
      assert level.(29) == 1
      assert level.(31) == 2

      Trust.put_off_very_personal(ctx.me_file.id, DateTime.add(now, 31, :day))
      assert level.(210) == 1
      assert level.(212) == 2
    end

    test "one sensitive tag follows every three Everyday ones, never first", ctx do
      topic!(insert_category!("Body"), "Weight", %{sensitivity_score: 1})
      earn!(ctx.me_file, ctx.category, 25, 14)
      suggestions = TagRecommendations.suggestions(ctx.me_file.id, limit: :all, sensitivity: 2)

      assert suggestions |> Enum.map(& &1.sensitivity) |> Enum.take(8) == [0, 0, 0, 1, 0, 0, 0, 2]

      cards = TagRecommendations.pick_cards(suggestions)
      assert length(cards) == 3
      assert hd(cards).sensitivity == 0
      assert Enum.count(cards, &TagRecommendations.sensitive?/1) <= 1

      # One that comes up first waits a place instead of being passed over.
      later = suggestions |> Enum.drop(3) |> TagRecommendations.pick_cards()
      assert Enum.map(later, & &1.sensitivity) == [0, 1, 0]
    end
  end

  describe "requires relationships" do
    setup %{me_file: me_file, category: category} do
      source = topic!(category, "Pets")
      dog = option!(source, "Dog")
      target = topic!(category, "Dog food")
      insert_tag!(me_file, dog, "Dog")
      %{source: source, dog: dog, target: target}
    end

    test "a held source lifts the unanswered target", ctx do
      relate!(ctx.dog, ctx.target, "requires")
      other = topic!(ctx.category, "Another", %{display_order: 0})

      assert related?(ctx.me_file, ctx.target)
      ids = ids(ctx.me_file)

      assert Enum.find_index(ids, &(&1 == ctx.target.id)) <
               Enum.find_index(ids, &(&1 == other.id))
    end

    test "a child target lifts its parent", ctx do
      relate!(ctx.dog, option!(ctx.target, "Kibble"), "requires")
      assert related?(ctx.me_file, ctx.target)
    end

    test "the edge is not reversed and other kinds are not affinity", ctx do
      relate!(ctx.target, ctx.dog, "requires")
      relate!(ctx.dog, ctx.target, "excludes")
      relate!(ctx.dog, ctx.target, "conflicts")
      refute related?(ctx.me_file, ctx.target)
    end

    test "a skipped source does not count", ctx do
      skipped_topic = topic!(ctx.category, "Cats")
      skip = option!(skipped_topic, "Skip", %{is_skipped_tag: true})
      insert_tag!(ctx.me_file, skip, "Skip")
      relate!(skip, ctx.target, "requires")
      refute related?(ctx.me_file, ctx.target)
    end

    test "a sensitive or out-of-scope source is not used", ctx do
      relate!(ctx.dog, ctx.target, "requires")
      grant = %{scope: %{"trait_ids" => [ctx.target.id]}}
      refute related?(ctx.me_file, ctx.target, grant: grant)

      ctx.source |> Ecto.Changeset.change(sensitivity_score: 2) |> Repo.update!()
      refute related?(ctx.me_file, ctx.target)
    end
  end

  describe "second chances" do
    setup %{me_file: me_file, category: category} do
      topic = topic!(category, "Commute")
      skip = option!(topic, "Prefer not to say", %{is_skipped_tag: true})
      now = DateTime.utc_now()
      skip!(me_file, skip, DateTime.add(now, -1, :hour))
      %{topic: topic, skip: skip, now: now}
    end

    # As a save does: the old answer goes and a new row carries the date.
    defp skip!(me_file, skip, at) do
      Repo.delete_all(from t in MeFileTag, where: t.trait_id == ^skip.id)

      me_file
      |> insert_tag!(skip, skip.trait_name)
      |> Ecto.Changeset.change(
        added_date: at |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
      )
      |> Repo.update!()
    end

    defp returning(ctx, days, opts \\ []) do
      opts =
        Keyword.merge(
          [
            limit: :all,
            second_chances: true,
            essentials_order: %{ctx.topic.id => 1},
            now: ctx.now |> DateTime.add(days, :day) |> DateTime.to_naive()
          ],
          opts
        )

      ctx.me_file.id
      |> TagRecommendations.suggestions(opts)
      |> Enum.find(&(&1.id == ctx.topic.id))
    end

    defp add_topics!(ctx, count) do
      for n <- 1..count do
        parent = topic!(ctx.category, "Since #{n}")
        insert_tag!(ctx.me_file, option!(parent, "Yes #{n}"), "Yes")
        parent
      end
    end

    test "a linked tag added since brings one back after 30 days", ctx do
      [source] = add_topics!(ctx, 1)
      relate!(source, ctx.topic, "requires")

      refute returning(ctx, 29)

      assert %{returning?: true, reason: "Goes with your Since 1 tag"} = returning(ctx, 31)
    end

    test "a sensitive tag never brings one back, since the card would name it", ctx do
      [source] = add_topics!(ctx, 1)
      relate!(source, ctx.topic, "requires")
      source |> Ecto.Changeset.change(sensitivity_score: 1) |> Repo.update!()
      refute returning(ctx, 31)
    end

    test "after 180 days it comes back only to someone still tagging", ctx do
      add_topics!(ctx, 2)
      refute returning(ctx, 181)

      insert_tag!(ctx.me_file, option!(topic!(ctx.category, "Third"), "Yes"), "Yes")
      refute returning(ctx, 179)
      assert %{returning?: true, reason: "Another look?"} = returning(ctx, 181)
    end

    test "without scores only Essentials come back, and only where they are asked for", ctx do
      add_topics!(ctx, 3)
      assert returning(ctx, 181)
      refute returning(ctx, 181, essentials_order: %{})
      refute returning(ctx, 181, second_chances: false)

      ctx.topic |> Ecto.Changeset.change(sensitivity_score: 1) |> Repo.update!()
      refute returning(ctx, 181, sensitivity: 2)
    end

    test "one of the best matches for this MeFile comes back, after the same wait", ctx do
      [source | _] = add_topics!(ctx, 3)
      others = for n <- 1..5, do: topic!(ctx.category, "Open #{n}")

      scored = fn near_match ->
        others
        |> Map.new(&{&1.id, %{near_match: 0.5, creator: 0.0}})
        |> Map.put(ctx.topic.id, %{near_match: near_match, creator: 1.0})
      end

      best = [essentials_order: %{}, opportunity: scored.(1.0)]
      refute returning(ctx, 179, best)
      assert %{returning?: true, reason: "Another look?"} = returning(ctx, 181, best)

      # Sixth of six, then no match at all.
      for near_match <- [0.4, 0.0] do
        refute returning(ctx, 181, essentials_order: %{}, opportunity: scored.(near_match))
      end

      relate!(source, ctx.topic, "requires")
      refute returning(ctx, 29, best)
      assert returning(ctx, 31, best)

      History.snooze(ctx.me_file.id, ctx.topic.id, "builder", DateTime.add(ctx.now, 181, :day))
      refute returning(ctx, 187, best)
      assert returning(ctx, 189, best)
    end

    test "Later still holds it, and a second skip ends it", ctx do
      add_topics!(ctx, 3)
      History.snooze(ctx.me_file.id, ctx.topic.id, "builder", DateTime.add(ctx.now, 181, :day))
      refute returning(ctx, 182)
      assert returning(ctx, 189)

      # Seen again and left alone: still open to a change of mind.
      History.record_return(ctx.me_file.id, ctx.topic.id, DateTime.add(ctx.now, -50, :minute))
      assert returning(ctx, 189)

      skip!(ctx.me_file, ctx.skip, DateTime.add(ctx.now, -40, :minute))
      refute returning(ctx, 900)
    end

    test "a real answer, or a stop asked of Qai, ends it too", ctx do
      add_topics!(ctx, 3)
      assert returning(ctx, 181)

      yes = insert_tag!(ctx.me_file, option!(ctx.topic, "Yes"), "Yes")
      refute returning(ctx, 181)
      Repo.delete!(yes)
      assert returning(ctx, 181)

      History.not_interested(ctx.me_file.id, ctx.topic.id, "qai", ctx.now)
      refute returning(ctx, 181)
    end

    test "one per set, and never the first card" do
      card = fn id, returning? ->
        %{id: id, category_id: id, sensitivity: 0, returning?: returning?}
      end

      suggestions = [card.(1, true), card.(2, true), card.(3, false), card.(4, false)]

      assert suggestions |> TagRecommendations.pick_cards() |> Enum.map(& &1.id) == [3, 1, 4]
      assert TagRecommendations.pick_cards([card.(1, true)]) == []
    end
  end

  test "a card can be skipped only when its topic has a skip answer",
       %{me_file: me_file, category: category} do
    [open, none, exempt] = for n <- 1..3, do: topic!(category, "Topic #{n}")

    for parent <- [open, exempt],
        do: option!(parent, "Skip #{parent.id}", %{is_skipped_tag: true})

    exempt |> Ecto.Changeset.change(skip_exempt: true) |> Repo.update!()

    skippable = me_file.id |> TagRecommendations.suggestions() |> Map.new(&{&1.id, &1.skippable?})
    assert skippable == %{open.id => true, none.id => false, exempt.id => false}
  end

  describe "history" do
    setup %{category: category}, do: %{topic: topic!(category, "Commute")}

    test "later lasts 7, 30, then 90 days", %{me_file: me_file, topic: topic} do
      now = ~U[2026-12-21 12:00:00Z]

      for days <- [7, 30, 90, 90] do
        History.snooze(me_file.id, topic.id, "builder", now)
        row = Repo.get_by!(MeFileTagSuggestion, me_file_id: me_file.id, trait_id: topic.id)
        assert row.snoozed_until == DateTime.add(now, days, :day)
      end
    end

    test "a snooze ends by itself; a stop asked of Qai does not",
         %{me_file: me_file, topic: topic} do
      now = DateTime.utc_now()
      History.snooze(me_file.id, topic.id, "builder", now)
      refute topic.id in ids(me_file)

      later = now |> DateTime.add(8, :day) |> DateTime.to_naive()
      assert topic.id in ids(me_file, now: later)

      History.not_interested(me_file.id, topic.id, "qai", now)
      far = now |> DateTime.add(900, :day) |> DateTime.to_naive()
      refute topic.id in ids(me_file, now: far)
    end

    test "a reload is one showing", %{me_file: me_file, topic: topic} do
      now = ~U[2026-12-21 12:00:00Z]
      count = fn -> Repo.get_by!(MeFileTagSuggestion, trait_id: topic.id).shown_count end

      History.record_shown(me_file.id, [topic.id], "builder", now)
      History.record_shown(me_file.id, [topic.id], "builder", DateTime.add(now, 60, :second))
      assert count.() == 1

      History.record_shown(me_file.id, [topic.id], "qai", DateTime.add(now, 2, :hour))
      assert count.() == 2
    end

    test "repeated showings move a tag down", %{
      me_file: me_file,
      category: category,
      topic: topic
    } do
      other = topic!(category, "Car", %{display_order: 50})
      assert hd(ids(me_file)) == topic.id

      History.record_shown(me_file.id, [topic.id], "builder")
      assert hd(ids(me_file)) == other.id
    end
  end

  test "done for now pauses until the next local day", %{me_file: me_file, user: user} do
    now = ~U[2026-12-21 20:00:00Z]
    user = %{user | timezone: "America/New_York"}

    refute Pause.active?(me_file.id, now)
    {:ok, until} = Pause.pause_for_local_day(me_file.id, user, now)

    assert until == ~U[2026-12-22 05:00:00Z]
    assert Pause.active?(me_file.id, now)
    refute Pause.active?(me_file.id, until)

    Pause.resume(me_file.id)
    refute Pause.active?(me_file.id, now)
  end
end
