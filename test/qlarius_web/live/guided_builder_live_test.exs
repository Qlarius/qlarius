defmodule QlariusWeb.GuidedBuilderLiveTest do
  # Rollout switches are global rows, so these tests do not run beside others.
  use QlariusWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures
  import Qlarius.TargetingFixtures

  alias Qlarius.Accounts
  alias Qlarius.Accounts.Acknowledgements
  alias Qlarius.MeCP.Suggestions
  alias Qlarius.Repo
  alias Qlarius.System, as: QSystem
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.MeFiles.{MeFileTagSuggestion, MeFileTraitNudge}
  alias Qlarius.YouData.TagRecommendations
  alias Qlarius.YouData.TagRecommendations.{History, Pause, Trust}
  alias Qlarius.YouData.TraitRelationships
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.Wallets.MeFileStatsBroadcaster

  setup %{conn: conn} do
    # Registration looks these up by id.
    sex = parent!(%{id: 1, trait_name: "Sex"})
    age = parent!(%{id: 93, trait_name: "Age"})
    male = parent!(%{id: 3, parent_trait_id: sex.id, trait_name: "Male"})
    age_band = parent!(%{id: 200_093, parent_trait_id: age.id, trait_name: "25-34"})

    Repo.query!(
      "SELECT setval(pg_get_serial_sequence('traits', 'id'), (SELECT MAX(id) FROM traits))"
    )

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "guided-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        sex_trait_id: male.id,
        age_trait_id: age_band.id
      })

    topics =
      for name <- ~w(Commute Pets Lunch Music Travel) do
        category = insert_category!("#{name} things")
        topic = topic!(category, name)

        %{
          topic: topic,
          yes: option!(topic, "#{name} yes"),
          no: option!(topic, "#{name} no"),
          skip: option!(topic, "#{name} skip", %{is_skipped_tag: true})
        }
      end

    me_file = Repo.preload(user, :me_file).me_file
    %{conn: log_in_user(conn, user), user: user, me_file: me_file, topics: topics}
  end

  defp parent!(attrs) do
    Repo.insert!(
      struct(
        Trait,
        Map.merge(%{input_type: "text", display_order: 1, modified_by: 0, added_by: 0}, attrs)
      )
    )
  end

  defp option!(parent, name, attrs \\ %{}) do
    nil
    |> insert_trait!(name, parent_trait_id: parent.id)
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
  end

  defp topic!(category, name) do
    category
    |> insert_trait!(name)
    |> Ecto.Changeset.change(input_type: "single_select")
    |> Repo.update!()
    |> survey_trait!("<p>How about #{name}?</p>")
  end

  defp open!(conn, path \\ "/me_file_builder") do
    {:ok, view, _html} = live(conn, path)
    render_async(view, 1000)
    view
  end

  defp card_ids(view) do
    ~r/id="guided-open-(\d+)"/
    |> Regex.scan(render(view), capture: :all_but_first)
    |> Enum.map(fn [id] -> String.to_integer(id) end)
  end

  defp entry(ctx, id), do: Enum.find(ctx.topics, &(&1.topic.id == id))

  defp save(view, trait_id, child_id) do
    view |> element("#guided-open-#{trait_id}") |> render_click()

    render_submit(view, "save_tags", %{
      "trait_id" => to_string(trait_id),
      "child_trait_ids" => [to_string(child_id)]
    })
  end

  defp yes(ctx, id), do: entry(ctx, id).yes.id

  defp finish_set(view, ctx) do
    ids = card_ids(view)
    for id <- ids, do: save(view, id, yes(ctx, id))
    ids
  end

  defp seen(view, id), do: render_hook(view, "guided_seen", %{"id" => to_string(id)})

  defp shown_count(ctx, id) do
    case Repo.get_by(MeFileTagSuggestion, me_file_id: ctx.me_file.id, trait_id: id) do
      nil -> 0
      row -> row.shown_count
    end
  end

  test "a saved follow-on stays visible and red in MeFile when its trigger is removed", ctx do
    [trigger, follow_on | _] = ctx.topics
    prerequisite!(follow_on.topic, trigger.yes)
    held_trigger = insert_tag!(ctx.me_file, trigger.yes, trigger.yes.trait_name)
    insert_tag!(ctx.me_file, follow_on.yes, follow_on.yes.trait_name)

    Repo.delete!(held_trigger)
    view = open!(ctx.conn, "/me_file")
    assert has_element?(view, "#trait-card-#{follow_on.topic.id}")

    view
    |> element("button[phx-click='set_tag_status'][phx-value-status='red']")
    |> render_click()

    assert has_element?(view, "#trait-card-#{follow_on.topic.id}")
    assert has_element?(view, ".trait-signal--red + #trait-card-#{follow_on.topic.id}")

    view
    |> element("#trait-card-#{follow_on.topic.id}")
    |> render_click()

    assert render(view) =~ "Missing prerequisite"
    assert has_element?(view, "a[href*='trait_id=#{trigger.topic.id}']")
  end

  test "Guided cannot save an open follow-on after its trigger is removed elsewhere", ctx do
    view = open!(ctx.conn)
    [first, follow_id | _] = card_ids(view)
    follow_on = entry(ctx, follow_id)
    following = entry(ctx, first)
    trigger = Enum.find(ctx.topics, &(&1.topic.id not in card_ids(view)))
    prerequisite!(follow_on.topic, trigger.yes)
    held_trigger = insert_tag!(ctx.me_file, trigger.yes, trigger.yes.trait_name)
    view |> element("#guided-open-#{follow_id}") |> render_click()

    Repo.delete!(held_trigger)

    render_submit(view, "save_tags", %{
      "trait_id" => to_string(follow_id),
      "child_trait_ids" => [to_string(follow_on.yes.id)]
    })

    assert MeFiles.real_tags(ctx.me_file.id, follow_id) == []
    refute follow_id in card_ids(view)
    assert following.topic.id in card_ids(view)
  end

  defp prerequisite!(follow_on, trigger) do
    {:ok, _} =
      TraitRelationships.create(%{
        trait_id: follow_on.id,
        related_trait_id: trigger.id,
        kind: "prerequisite"
      })
  end

  test "Builder is the default: three tags in a row, and nothing about demand", ctx do
    dead = ctx.conn |> get("/me_file_builder") |> html_response(200)
    assert dead =~ "guided-builder-skeleton"

    view = open!(ctx.conn)
    html = render(view)
    [first | _] = ids = card_ids(view)

    assert html =~ "Build your MeFile, three tags at a time."
    assert length(ids) == 3
    assert has_element?(view, "#guided-deck-1[data-start='guided-card-#{first}']")
    assert has_element?(view, "#guided-card-#{first} .guided-card__title", "How about")
    assert has_element?(view, "#guided-card-#{first} .btn-primary", "Add tag")

    for {id, n} <- Enum.with_index(ids, 1) do
      assert has_element?(
               view,
               ".guided-dot[data-go='guided-card-#{id}'][aria-label='Tag #{n} of 3, not added yet']"
             )
    end

    refute has_element?(view, ".guided-dot--done")
    refute has_element?(view, "#guided-finish")
    refute html =~ "&lt;p&gt;"
    refute html =~ "campaign"
    assert has_element?(view, "#guided-done", "Done for now")
    refute has_element?(view, ".builder-index")
    refute has_element?(view, "#onboarding-tip")
  end

  test "the ad badge holds still while tagging", ctx do
    view = open!(ctx.conn)
    before = :sys.get_state(view.pid).socket.assigns.current_scope

    owner = %{marketer_id: marketer_fixture().id}
    group = trait_group_fixture(owner, [trait_fixture(parent_trait_fixture())])
    offer_fixture(ctx.me_file, live_campaign_fixture(target_fixture(owner, [[group]])))
    MeFileStatsBroadcaster.broadcast_stats_updated(ctx.me_file.id)
    render(view)

    held = :sys.get_state(view.pid).socket.assigns.current_scope
    assert held.ads_count == before.ads_count
    assert held.offered_amount == before.offered_amount

    refute open!(ctx.conn) |> then(&:sys.get_state(&1.pid).socket.assigns.current_scope.ads_count) ==
             before.ads_count
  end

  test "the switch shows the Index and back", ctx do
    view = open!(ctx.conn)
    view |> element("#builder-view-switch button", "Index") |> render_click()
    assert_patch(view, "/me_file_builder?view=index")
    assert has_element?(view, ".builder-index")
    refute has_element?(view, "#guided-builder")

    view |> element("#builder-view-switch button", "Guided") |> render_click()
    assert_patch(view, "/me_file_builder")
    assert has_element?(view, "#guided-builder")
  end

  test "a save completes its card in place, then moves to the next one", ctx do
    view = open!(ctx.conn)
    [first, second, third] = card_ids(view)
    %{yes: yes} = entry(ctx, first)

    save(view, first, yes.id)

    assert has_element?(view, "#builder-save-status", "Nice! Tag saved to your MeFile.")
    assert has_element?(view, "#guided-card-#{first}.guided-card--saved", "Tag added")
    assert has_element?(view, "#guided-card-#{first} .guided-saved__tags", yes.trait_name)
    assert has_element?(view, ".guided-dot--done[data-go='guided-card-#{first}']")
    assert card_ids(view) == [first, second, third]
    refute has_element?(view, ".tag-edit-modal.modal-open")

    next = "guided-card-#{second}"
    assert_push_event(view, "guided_go", %{id: ^next, delay: delay, focus: true})
    assert delay > 0
  end

  test "each save shows a fresh confirmation, and leaving the view clears it", ctx do
    view = open!(ctx.conn)
    [first, second | _] = card_ids(view)

    save(view, first, yes(ctx, first))
    assert has_element?(view, "#builder-save-message-1.guided-status__message")

    save(view, second, yes(ctx, second))
    assert has_element?(view, "#builder-save-message-2")
    refute has_element?(view, "#builder-save-message-1")

    view |> element("#builder-view-switch button", "Index") |> render_click()
    refute has_element?(view, ".guided-status__message")
  end

  test "answering out of order comes back for the one left behind", ctx do
    view = open!(ctx.conn)
    [first, second, third] = card_ids(view)

    save(view, second, yes(ctx, second))
    third_card = "guided-card-#{third}"
    assert_push_event(view, "guided_go", %{id: ^third_card})

    save(view, third, yes(ctx, third))
    first_card = "guided-card-#{first}"
    assert_push_event(view, "guided_go", %{id: ^first_card})
    refute has_element?(view, "#guided-finish")
  end

  test "changing a saved answer keeps its card in view", ctx do
    view = open!(ctx.conn)
    [first | _] = card_ids(view)
    save(view, first, yes(ctx, first))
    assert_push_event(view, "guided_go", %{})

    save(view, first, entry(ctx, first).no.id)
    assert has_element?(view, "#guided-card-#{first} .guided-saved__tags", "no")
    refute_push_event(view, "guided_go", %{}, 50)
  end

  test "coming back from the Index starts at the first unanswered card", ctx do
    view = open!(ctx.conn)
    [first, second | _] = card_ids(view)
    save(view, first, yes(ctx, first))

    view |> element("#builder-view-switch button", "Index") |> render_click()
    view |> element("#builder-view-switch button", "Guided") |> render_click()
    assert has_element?(view, "#guided-deck-1[data-start='guided-card-#{second}']")
  end

  test "cancel and an unchanged save are not confirmed as new tags", ctx do
    view = open!(ctx.conn)
    [first | _] = card_ids(view)
    status = "#builder-save-status"

    view |> element("#guided-open-#{first}") |> render_click()
    render_click(view, "close_modal")
    refute has_element?(view, status, "saved")

    save(view, first, yes(ctx, first))
    assert has_element?(view, status, "saved")
    save(view, first, yes(ctx, first))
    refute has_element?(view, status, "saved")
  end

  test "Skip saves the skip answer and completes its card in place", ctx do
    view = open!(ctx.conn)
    [first, second, third] = card_ids(view)
    %{topic: topic, skip: skip} = entry(ctx, first)

    view |> element("#guided-card-#{first} button", "Skip") |> render_click()
    assert MeFiles.skipped_tag(ctx.me_file.id, topic.id) == skip.trait_name
    assert card_ids(view) == [first, second, third]
    assert has_element?(view, "#guided-card-#{first}.guided-card--saved", "Skipped")
    assert has_element?(view, ".guided-dot--done[data-go='guided-card-#{first}']")
    assert has_element?(view, "#builder-save-status", "Skipped. You can change it anytime.")

    next = "guided-card-#{second}"
    assert_push_event(view, "guided_go", %{id: ^next, delay: 1100})

    # From the editor it is the same choice, and it counts toward the set.
    save(view, second, entry(ctx, second).skip.id)
    assert has_element?(view, "#guided-card-#{second}.guided-card--saved", "Skipped")
    save(view, third, yes(ctx, third))
    assert has_element?(view, "#guided-finish", "You added 3 tags")

    save(view, first, yes(ctx, first))
    assert has_element?(view, "#guided-card-#{first}", "Tag added")
    refute MeFiles.skipped_tag(ctx.me_file.id, topic.id)
  end

  test "a skipped tag comes back once, and skipping it again is for good", ctx do
    now = NaiveDateTime.utc_now(:second)
    %{topic: topic, skip: skip} = hd(ctx.topics)
    essential_survey!(topic)

    age! = fn tag, days ->
      tag
      |> Ecto.Changeset.change(added_date: NaiveDateTime.add(now, -days, :day))
      |> Repo.update!()
    end

    ctx.me_file |> insert_tag!(skip, skip.trait_name) |> age!.(200)

    # Three topics since the skip show someone still tagging.
    since =
      for n <- 1..3 do
        parent = topic!(insert_category!("Since #{n}"), "Since #{n}")
        ctx.me_file |> insert_tag!(option!(parent, "Since #{n} yes"), "Yes") |> age!.(10)
      end

    view = open!(ctx.conn)
    assert topic.id in card_ids(view)
    refute hd(card_ids(view)) == topic.id
    assert has_element?(view, "#guided-card-#{topic.id}", "Another look?")

    view |> element("#guided-card-#{topic.id} button", "Skip") |> render_click()
    assert has_element?(view, "#guided-card-#{topic.id}.guided-card--saved", "Skipped")

    assert History.by_trait(ctx.me_file.id)[topic.id].returned_at

    # Tagging goes on after the second skip, which would bring back a first one.
    for tag <- since, do: age!.(tag, -1)
    later = NaiveDateTime.add(now, 900, :day)
    opts = [second_chances: true, now: later, limit: :all]
    refute topic.id in Enum.map(TagRecommendations.suggestions(ctx.me_file.id, opts), & &1.id)
  end

  defp essential_survey!(topic) do
    survey_id =
      Repo.one!(
        from(s in "survey_question_surveys",
          join: q in "survey_questions",
          on: q.id == s.survey_question_id,
          where: q.trait_id == ^topic.id,
          select: s.survey_id
        )
      )

    {:ok, _} = QSystem.set_global_variable("STRONG_START_SURVEY_ID", to_string(survey_id))
  end

  test "a finished set moves to a closing card, which can deal another", ctx do
    for name <- ~w(Books Cars), do: topic!(insert_category!("#{name} things"), name)
    view = open!(ctx.conn)
    ids = view |> card_ids() |> Enum.filter(&entry(ctx, &1))

    # Cards from the two extra topics have no answers to save here.
    for id <- card_ids(view) -- ids, do: render_click(view, "guided_later", %{"id" => "#{id}"})
    first_set = finish_set(view, ctx)

    assert_push_event(view, "guided_go", %{id: "guided-finish", delay: 1100})
    assert has_element?(view, "#guided-finish", "You added 3 tags")
    assert has_element?(view, "#guided-finish #guided-done", "Done for now")
    assert has_element?(view, ".guided-dot--done[data-go='guided-finish']")
    refute has_element?(view, "#guided-shuffle")

    view |> element("#guided-next-button", "Load 3 more") |> render_click()
    render_async(view)
    next_set = card_ids(view)
    assert next_set != []
    assert next_set -- first_set == next_set
    refute has_element?(view, "#guided-finish")
    refute has_element?(view, ".guided-dot--done")
  end

  test "Load 3 more looks again when fewer than three are left", ctx do
    view = open!(ctx.conn)
    done = finish_set(view, ctx)
    view |> element("#guided-next-button") |> render_click()
    render_async(view)

    left = Enum.map(ctx.topics, & &1.topic.id) -- done
    assert Enum.sort(card_ids(view)) == Enum.sort(left)

    finish_set(view, ctx)
    assert has_element?(view, "#guided-finish", "You added 2 tags")
    view |> element("#guided-next-button") |> render_click()
    render_async(view)
    assert has_element?(view, "#guided-message-title", "Nothing new to suggest")
  end

  test "removing a saved answer reopens its card and the set", ctx do
    view = open!(ctx.conn)
    [first | _] = finish_set(view, ctx)
    assert has_element?(view, "#guided-finish")

    view |> element("#guided-open-#{first}") |> render_click()
    render_click(view, "confirm_delete_tags")
    refute has_element?(view, "#guided-finish")
    assert has_element?(view, "#guided-card-#{first} .btn-primary", "Add tag")
  end

  test "Later replaces only that card and saves nothing", ctx do
    view = open!(ctx.conn)
    [first | rest] = card_ids(view)

    view |> element("#guided-card-#{first} button", "Later") |> render_click()
    refute first in card_ids(view)
    assert rest -- card_ids(view) == []
    assert History.suppressed?(History.by_trait(ctx.me_file.id)[first], DateTime.utc_now())
    refute MeFiles.skipped_tag(ctx.me_file.id, first)

    [replacement | _] = card_ids(view)
    card = "guided-card-#{replacement}"
    assert_push_event(view, "guided_go", %{id: ^card, delay: 0})
  end

  test "Shuffle swaps only unanswered cards and rejects nothing", ctx do
    view = open!(ctx.conn)
    [first | rest] = card_ids(view)
    save(view, first, yes(ctx, first))

    view |> element("#guided-shuffle") |> render_click()
    assert [^first | shuffled] = card_ids(view)
    assert length(shuffled) == 2
    refute shuffled == rest

    now = DateTime.utc_now()

    refute Enum.any?(History.by_trait(ctx.me_file.id), fn {_, h} ->
             History.suppressed?(h, now)
           end)
  end

  test "Done for now pauses suggestions; an explicit visit still works", ctx do
    view = open!(ctx.conn)
    view |> element("#guided-done") |> render_click()
    assert has_element?(view, "#guided-message-title", "all set for today")
    assert Pause.active?(ctx.me_file.id)

    assert ctx.conn |> open!() |> card_ids() |> length() == 3
  end

  test "a card counts as shown once it reaches the middle", ctx do
    survey_id =
      Repo.one!(
        from(s in "survey_question_surveys",
          join: q in "survey_questions",
          on: q.id == s.survey_question_id,
          where: q.trait_id == ^hd(ctx.topics).topic.id,
          select: s.survey_id
        )
      )

    view = open!(ctx.conn, "/me_file_builder?survey_id=#{survey_id}")
    assert Repo.aggregate(MeFileTagSuggestion, :count) == 0

    render_click(view, "close_slide_over")
    render_async(view)
    [first, second, _third] = card_ids(view)
    assert Repo.aggregate(MeFileTagSuggestion, :count) == 0

    for id <- [first, first, second], do: seen(view, id)
    for id <- [first, second], do: assert(shown_count(ctx, id) == 1)

    # Not on a card, and not a number.
    seen(view, hd(Enum.map(ctx.topics, & &1.topic.id) -- card_ids(view)))
    seen(view, "x")
    assert Repo.aggregate(MeFileTagSuggestion, :count) == 2
  end

  test "a due Skip nudge is kept until a list that shows it is on screen", ctx do
    %{topic: topic, skip: skip} = hd(ctx.topics)
    topic |> Ecto.Changeset.change(nudge_text: "Still skipping?", ripen_days: 1) |> Repo.update!()
    tag = insert_tag!(ctx.me_file, skip, skip.trait_name)
    tag |> Ecto.Changeset.change(added_date: ~N[2026-01-01 00:00:00]) |> Repo.update!()

    view = open!(ctx.conn)
    assert Repo.aggregate(MeFileTraitNudge, :count) == 0

    view |> element("#builder-view-switch button", "Index") |> render_click()
    assert Repo.aggregate(MeFileTraitNudge, :count) == 1
  end

  test "pending Qai reviews are one tap away", ctx do
    %{topic: topic, yes: yes} = hd(ctx.topics)
    grant = insert_grant!(ctx.me_file, insert_client!(%{name: "Qai"}), %{tier: 2, scope: %{}})

    {:ok, suggestion} =
      Suggestions.create_suggestion(grant, topic.id, %{proposed_values: [yes.trait_name]})

    view = open!(ctx.conn)
    view |> element("#guided-qai-review", "1 tag") |> render_click()
    assert has_element?(view, "#qai-suggestion-#{suggestion.id}")
  end

  test "closing a search returns to the view it came from", ctx do
    view = open!(ctx.conn, "/me_file_builder?view=index&q=commute")
    render_click(view, "toggle_trait_search")
    assert_patch(view, "/me_file_builder?view=index")

    view = open!(ctx.conn, "/me_file_builder?q=commute")
    render_click(view, "toggle_trait_search")
    assert_patch(view, "/me_file_builder")
    render_async(view)
    assert length(card_ids(view)) == 3
  end

  test "with nothing left to suggest, Builder offers the Index", ctx do
    for %{topic: topic} <- ctx.topics, do: History.not_interested(ctx.me_file.id, topic.id, "qai")
    view = open!(ctx.conn)
    assert has_element?(view, "#guided-message-title", "Nothing new to suggest")
    assert has_element?(view, "#guided-builder button", "Open the Index")
  end

  test "a card action for a trait that is not on a card does nothing", ctx do
    view = open!(ctx.conn)
    other = topic!(insert_category!("Other"), "Other")
    render_click(view, "guided_skip", %{"id" => to_string(other.id)})
    render_click(view, "guided_later", %{"id" => to_string(other.id)})
    render_click(view, "guided_open", %{"id" => to_string(other.id)})
    refute Map.has_key?(History.by_trait(ctx.me_file.id), other.id)
    refute has_element?(view, ".tag-edit-modal.modal-open")
  end

  test "the Index-only rollback needs no deploy", ctx do
    {:ok, _} = QSystem.set_global_variable("MEFILE_BUILDER_MODE", "index")
    view = open!(ctx.conn)
    refute has_element?(view, "#builder-view-switch")
    refute has_element?(view, "#guided-builder")
    assert has_element?(view, ".builder-index")
  end

  describe "sensitive tags" do
    setup ctx do
      private = topic!(insert_category!("Beliefs"), "Faith")
      private |> Ecto.Changeset.change(sensitivity_score: 2) |> Repo.update!()
      personal = topic!(insert_category!("Money"), "Income")
      personal |> Ecto.Changeset.change(sensitivity_score: 1) |> Repo.update!()

      for topic <- [private, personal], do: option!(topic, "Yes")

      earlier = insert_category!("Earlier")

      for n <- 1..25 do
        insert_tag!(ctx.me_file, option!(insert_trait!(earlier, "Earlier #{n}"), "Yes"), "Yes")
      end

      %{private: private, personal: personal}
    end

    defp joined!(ctx, days) do
      joined = NaiveDateTime.utc_now() |> NaiveDateTime.add(-days, :day)

      Repo.update_all(from(m in MeFiles.MeFile, where: m.id == ^ctx.me_file.id),
        set: [created_at: joined]
      )
    end

    defp accept!(ctx) do
      {:ok, _} =
        Acknowledgements.record_acceptance(ctx.me_file.id, ctx.user.id, "me_file_builder")
    end

    # The first set is Everyday, so a sensitive card turns up in the second.
    defp second_set!(conn) do
      view = open!(conn)
      view |> element("#guided-shuffle") |> render_click()
      view
    end

    test "a new MeFile sees no sensitive cards", ctx do
      view = open!(ctx.conn)

      for _ <- 1..3 do
        refute ctx.private.id in card_ids(view)
        refute ctx.personal.id in card_ids(view)
        view |> element("#guided-shuffle") |> render_click()
      end
    end

    test "the first set is Everyday even once sensitive tags are earned", ctx do
      joined!(ctx, 14)
      accept!(ctx)
      Trust.include_very_personal(ctx.me_file.id)
      ids = card_ids(open!(ctx.conn))
      assert length(ids) == 3
      refute Enum.any?(ids, &(&1 in [ctx.private.id, ctx.personal.id]))
    end

    test "the first Personal card opens the notice, then the editor", ctx do
      joined!(ctx, 14)
      {:ok, _} = Acknowledgements.record_notice(ctx.me_file.id, ctx.user.id, "connect")
      view = second_set!(ctx.conn)
      card = "#guided-open-#{ctx.personal.id}"

      assert has_element?(view, "#guided-builder", "Personal")
      refute ctx.private.id in card_ids(view)
      refute has_element?(view, "#sensitivity-notice")

      view |> element(card) |> render_click()
      assert has_element?(view, "#sensitivity-notice", Acknowledgements.notice().title)
      refute has_element?(view, ".tag-edit-modal.modal-open")

      view |> element("#sensitivity-notice-later") |> render_click()
      refute has_element?(view, "#sensitivity-notice")
      refute has_element?(view, ".tag-edit-modal.modal-open")
      refute Acknowledgements.accepted?(ctx.me_file.id)

      view |> element(card) |> render_click()
      view |> element("#sensitivity-notice-start") |> render_click()
      assert has_element?(view, ".tag-edit-modal.modal-open", "Income")
      assert Acknowledgements.accepted?(ctx.me_file.id)

      render_click(view, "close_modal")
      view |> element(card) |> render_click()
      refute has_element?(view, "#sensitivity-notice")
      assert has_element?(view, ".tag-edit-modal.modal-open")
    end

    test "the first Very personal card asks for a yes, once, and it can be taken back", ctx do
      joined!(ctx, 14)
      accept!(ctx)
      Repo.update!(Ecto.Changeset.change(ctx.personal, is_active: false))
      view = second_set!(ctx.conn)
      card = "#guided-open-#{ctx.private.id}"
      refute hd(card_ids(view)) == ctx.private.id

      view |> element(card) |> render_click()
      assert has_element?(view, "#very-personal-prompt")
      refute has_element?(view, ".tag-edit-modal.modal-open")
      render_click(view, "close_modal")
      assert ctx.private.id in card_ids(view)
      refute Trust.very_personal_included?(ctx.me_file.id)

      view |> element(card) |> render_click()
      view |> element("#very-personal-yes") |> render_click()
      assert Trust.very_personal_included?(ctx.me_file.id)
      assert has_element?(view, ".tag-edit-modal.modal-open", "Faith")

      render_click(view, "close_modal")
      view |> element(card) |> render_click()
      refute has_element?(view, "#very-personal-prompt")

      view |> element("#very-personal-off") |> render_click()
      assert has_element?(view, "#very-personal-left-out")
      refute Trust.very_personal_included?(ctx.me_file.id)
      render_click(view, "close_modal")
      refute ctx.private.id in card_ids(view)
      refute ctx.private.id in card_ids(second_set!(ctx.conn))
    end

    test "Not now to Very personal closes it and rests those cards", ctx do
      joined!(ctx, 14)
      accept!(ctx)
      Repo.update!(Ecto.Changeset.change(ctx.personal, is_active: false))
      view = second_set!(ctx.conn)

      view |> element("#guided-open-#{ctx.private.id}") |> render_click()
      view |> element("#very-personal-later") |> render_click()
      refute has_element?(view, "#very-personal-prompt")
      refute has_element?(view, ".tag-edit-modal.modal-open")
      assert length(card_ids(view)) == 3
      refute ctx.private.id in card_ids(view)
      refute ctx.private.id in card_ids(second_set!(ctx.conn))
    end

    test "the yes can't be given without the question on screen", ctx do
      view = open!(ctx.conn)
      render_click(view, "guided_very_personal_yes")
      refute Trust.very_personal_included?(ctx.me_file.id)
    end

    test "a Very personal tag opened from the Index gets the notice, not the question", ctx do
      {:ok, view, _} = live(ctx.conn, "/me_file_builder?trait_id=#{ctx.private.id}")
      assert has_element?(view, "#sensitivity-notice")
      view |> element("#sensitivity-notice-start") |> render_click()
      refute has_element?(view, "#very-personal-prompt")
      assert has_element?(view, ".tag-edit-modal.modal-open", "Faith")
    end

    test "a sensitive card never opens a set while others are left", ctx do
      joined!(ctx, 14)
      accept!(ctx)
      Trust.include_very_personal(ctx.me_file.id)
      view = open!(ctx.conn)

      for _ <- 1..3 do
        view |> element("#guided-shuffle") |> render_click()
        ids = card_ids(view)
        assert Enum.count(ids, &(&1 in [ctx.private.id, ctx.personal.id])) <= 1
        refute hd(ids) in [ctx.private.id, ctx.personal.id]
      end
    end
  end
end
