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
  alias Qlarius.YouData.TagRecommendations.{History, Pause, Trust}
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
        %{topic: topic, yes: option!(topic, "#{name} yes"), no: option!(topic, "#{name} no")}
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
    render_async(view)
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

  defp shown_count(ctx, id) do
    case Repo.get_by(MeFileTagSuggestion, me_file_id: ctx.me_file.id, trait_id: id) do
      nil -> 0
      row -> row.shown_count
    end
  end

  test "Builder is the default: a spotlight, three more, and nothing about demand", ctx do
    dead = ctx.conn |> get("/me_file_builder") |> html_response(200)
    assert dead =~ "guided-builder-skeleton"

    view = open!(ctx.conn)
    html = render(view)

    assert html =~ "Build your MeFile, one tag at a time."
    assert length(card_ids(view)) == 4
    assert has_element?(view, ".guided-spotlight__title", "How about")
    assert view |> element(".guided-spotlight .btn-primary") |> render() =~ ~r/>\s*Add tag\s*</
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

  test "a save shows the tag on its card, leaves the others alone and opens nothing", ctx do
    view = open!(ctx.conn)
    [first | rest] = card_ids(view)
    %{yes: yes} = entry(ctx, first)

    save(view, first, yes.id)

    assert has_element?(view, "#builder-save-status", "Nice! Tag saved to your MeFile.")
    assert has_element?(view, "#guided-card-#{first} .guided-saved__tags", yes.trait_name)
    assert card_ids(view) == [first | rest]
    refute has_element?(view, ".tag-edit-modal.modal-open")
    assert_push_event(view, "focus", %{id: "guided-open-" <> _})

    view |> element("#guided-next-button") |> render_click()
    after_next = card_ids(view)
    refute first in after_next
    assert rest -- after_next == []
  end

  test "cancel, Skip and an unchanged save are not confirmed as new tags", ctx do
    view = open!(ctx.conn)
    [first, second | _] = card_ids(view)
    %{topic: topic, yes: yes} = entry(ctx, first)
    skip = option!(topic, "Skip", %{is_skipped_tag: true})
    status = "#builder-save-status"

    view |> element("#guided-open-#{first}") |> render_click()
    render_click(view, "close_modal")
    refute has_element?(view, status, "saved")

    save(view, first, skip.id)
    refute has_element?(view, status, "saved")
    refute has_element?(view, "#guided-card-#{first}")

    %{yes: yes_2} = entry(ctx, second)
    save(view, second, yes_2.id)
    assert has_element?(view, status, "saved")
    save(view, second, yes_2.id)
    refute has_element?(view, status, "saved")
    refute yes.id in Enum.map(MeFiles.real_tags(ctx.me_file.id, topic.id), &elem(&1, 0))
  end

  test "three new traits is a stopping point, offered once", ctx do
    view = open!(ctx.conn)
    ids = view |> card_ids() |> Enum.take(3)

    for id <- ids, do: save(view, id, entry(ctx, id).yes.id)
    assert has_element?(view, "#guided-stop", "good place to stop")

    view |> element("#guided-stop button", "Keep tagging") |> render_click()
    refute has_element?(view, "#guided-stop")
  end

  test "Maybe later and Not interested replace only that card; the second can be undone", ctx do
    view = open!(ctx.conn)
    [first | rest] = card_ids(view)

    view |> element("#guided-card-#{first} button", "Maybe later") |> render_click()
    refute first in card_ids(view)
    assert rest -- card_ids(view) == []
    assert History.suppressed?(History.by_trait(ctx.me_file.id)[first], DateTime.utc_now())

    [spotlight | _] = card_ids(view)
    view |> element("#guided-card-#{spotlight} button", "Not interested") |> render_click()
    refute spotlight in card_ids(view)

    view |> element("#guided-hidden button", "Suggest again") |> render_click()
    render_async(view)
    refute has_element?(view, "#guided-hidden")
    assert History.hidden(ctx.me_file.id) == []
  end

  test "Shuffle rejects nothing", ctx do
    view = open!(ctx.conn)
    before = card_ids(view)
    view |> element("#guided-shuffle") |> render_click()
    refute card_ids(view) == before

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

    assert ctx.conn |> open!() |> card_ids() |> length() == 4
  end

  test "only cards on screen count as shown", ctx do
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
    ids = card_ids(view)
    assert length(ids) == 4
    for id <- ids, do: assert(shown_count(ctx, id) == 1)
    assert Repo.aggregate(MeFileTagSuggestion, :count) == 4
  end

  test "a due Skip nudge is kept until a list that shows it is on screen", ctx do
    %{topic: topic} = hd(ctx.topics)
    topic |> Ecto.Changeset.change(nudge_text: "Still skipping?", ripen_days: 1) |> Repo.update!()
    tag = insert_tag!(ctx.me_file, option!(topic, "Skip", %{is_skipped_tag: true}), "Skip")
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
    assert length(card_ids(view)) == 4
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
    render_click(view, "guided_not_interested", %{"id" => to_string(other.id)})
    render_click(view, "guided_open", %{"id" => to_string(other.id)})
    assert History.hidden(ctx.me_file.id) == []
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

    test "a new MeFile sees no sensitive cards", ctx do
      view = open!(ctx.conn)
      refute ctx.private.id in card_ids(view)
      refute ctx.personal.id in card_ids(view)
    end

    test "the first Personal card opens the notice, then the editor", ctx do
      joined!(ctx, 14)
      {:ok, _} = Acknowledgements.record_notice(ctx.me_file.id, ctx.user.id, "connect")
      view = open!(ctx.conn)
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
      view = open!(ctx.conn)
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
      refute ctx.private.id in card_ids(open!(ctx.conn))
    end

    test "Not now to Very personal closes it and rests those cards", ctx do
      joined!(ctx, 14)
      accept!(ctx)
      Repo.update!(Ecto.Changeset.change(ctx.personal, is_active: false))
      view = open!(ctx.conn)

      view |> element("#guided-open-#{ctx.private.id}") |> render_click()
      view |> element("#very-personal-later") |> render_click()
      refute has_element?(view, "#very-personal-prompt")
      refute has_element?(view, ".tag-edit-modal.modal-open")
      assert length(card_ids(view)) == 4
      refute ctx.private.id in card_ids(view)
      refute ctx.private.id in card_ids(open!(ctx.conn))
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

    test "a sensitive card never moves into the spotlight while others are left", ctx do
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
