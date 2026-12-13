defmodule Qlarius.MeCP.SuggestionsTest do
  use Qlarius.DataCase, async: true

  import Qlarius.MeCPFixtures

  alias Qlarius.MeCP.{AccessLog, Grants, Suggestions}
  alias Qlarius.YouData.Surveys.{Survey, SurveyQuestion, SurveyQuestionSurvey}

  # Suggestions render as surveys, so suggestible traits need a question in an
  # active survey; a question alone (in no active survey) is orphaned.
  defp make_askable_question!(trait) do
    Repo.insert!(%SurveyQuestion{
      text: "Question about #{trait.trait_name}?",
      trait_id: trait.id,
      # Legacy bytea column holding ASCII "1" for active.
      active: "1",
      display_order: 1,
      added_by: 0,
      modified_by: 0
    })
  end

  defp put_in_survey!(question, opts \\ []) do
    survey =
      Repo.insert!(%Survey{
        name: Keyword.get(opts, :name, "Survey #{System.unique_integer([:positive])}"),
        active: Keyword.get(opts, :active, true),
        created_by: 0,
        updated_by: 0
      })

    Repo.insert!(%SurveyQuestionSurvey{
      survey_question_id: question.id,
      survey_id: survey.id,
      display_order: 1
    })

    survey
  end

  defp make_askable!(trait) do
    trait |> make_askable_question!() |> put_in_survey!()
    trait
  end

  # `survey: false` leaves the gap's question out of every survey, for tests
  # that build their own surveys (or need an orphaned trait).
  defp seed_with_gap!(opts \\ []) do
    ctx = seed!(%{tier: 2, scope: %{}})

    gap =
      insert_trait!(ctx.lifestyle, "Pet Ownership #{System.unique_integer([:positive])}")

    if Keyword.get(opts, :survey, true), do: make_askable!(gap), else: make_askable_question!(gap)

    Map.put(ctx, :gap, gap)
  end

  describe "create_suggestion/4" do
    test "queues a pending suggestion and logs one suggestion event" do
      ctx = seed_with_gap!()

      assert {:ok, suggestion} =
               Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{
                 proposed_values: ["Dog"],
                 reason: "User mentioned wanting to learn to knit with their dog nearby."
               })

      assert suggestion.status == "pending"
      assert suggestion.me_file_id == ctx.me_file.id
      assert suggestion.proposed_values == ["Dog"]

      [event] = AccessLog.list_events_for_grant(ctx.grant.id)
      assert event.kind == "suggestion"
      assert event.response_shape["form"] == "suggest_tag"
    end

    test "resolves trait names and rejects traits without survey questions" do
      ctx = seed_with_gap!()

      assert {:ok, _} = Suggestions.create_suggestion(ctx.grant, ctx.gap.trait_name, %{})

      # Housing (from the base seed) has no survey question.
      assert {:error, :not_askable} =
               Suggestions.create_suggestion(ctx.grant, ctx.housing.id, %{})

      assert {:error, :unknown_trait} =
               Suggestions.create_suggestion(ctx.grant, 999_999_999, %{})
    end

    test "suggesting costs no disclosure budget" do
      ctx = seed_with_gap!()
      capped = Repo.update!(change(ctx.grant, budget: %{"period" => "day", "max" => 0}))

      assert {:ok, _} = Suggestions.create_suggestion(capped, ctx.gap.id, %{})
    end

    test "dedupes against pending and recently dismissed; caps pending per grant" do
      ctx = seed_with_gap!()

      assert {:ok, suggestion} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})
      assert {:ok, :already_suggested} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})

      # Dismissal starts a cooldown rather than reopening the door.
      :ok = Suggestions.dismiss(suggestion.id, ctx.me_file.id)
      assert {:ok, :already_suggested} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})

      # Cap: fill to the limit with distinct askable traits.
      for i <- 1..(Suggestions.max_pending_per_grant() - 0) do
        trait = insert_trait!(ctx.lifestyle, "Filler #{i}-#{System.unique_integer()}")
        make_askable!(trait)
        Suggestions.create_suggestion(ctx.grant, trait.id, %{})
      end

      overflow = make_askable!(insert_trait!(ctx.lifestyle, "Overflow"))

      assert {:error, :suggestion_limit_reached} =
               Suggestions.create_suggestion(ctx.grant, overflow.id, %{})
    end

    test "scope containment and revoked grants refuse" do
      ctx = seed_with_gap!()
      scoped = Repo.update!(change(ctx.grant, scope: %{"category_ids" => [ctx.demo.id]}))

      assert {:error, :out_of_scope} = Suggestions.create_suggestion(scoped, ctx.gap.id, %{})

      {:ok, revoked} = Grants.revoke_grant(ctx.grant)
      assert {:error, :revoked} = Suggestions.create_suggestion(revoked, ctx.gap.id, %{})
    end

    test "reason is truncated and cleared on dismissal" do
      ctx = seed_with_gap!()
      long = String.duplicate("a", 500)

      assert {:ok, suggestion} =
               Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{reason: long})

      assert String.length(suggestion.reason) == 280

      :ok = Suggestions.dismiss(suggestion.id, ctx.me_file.id)
      reloaded = Repo.get!(Qlarius.MeCP.Suggestions.TagSuggestion, suggestion.id)
      assert reloaded.status == "dismissed"
      assert reloaded.reason == nil
    end
  end

  describe "observed gaps (hybrid loop)" do
    alias Qlarius.MeCP.Oracle

    test "an empty ask_me answer queues an observed suggestion with one event total" do
      ctx = seed_with_gap!()

      assert {:ok, false} = Oracle.ask(ctx.grant, {:has_trait, ctx.gap.id})

      [suggestion] = Suggestions.list_pending_for_me_file(ctx.me_file.id)
      assert suggestion.source == "observed"
      assert suggestion.trait_id == ctx.gap.id
      assert suggestion.reason == nil

      # Exactly one event: the oracle read. Observation logs nothing extra.
      [event] = AccessLog.list_events_for_grant(ctx.grant.id)
      assert event.kind == "oracle"
    end

    test "an answered ask_me queues nothing" do
      ctx = seed_with_gap!()
      make_askable!(ctx.pets)

      assert {:ok, true} = Oracle.ask(ctx.grant, {:has_trait, ctx.pets.id})
      assert Suggestions.pending_count_for_me_file(ctx.me_file.id) == 0
    end

    test "search_traits queues the top gap once; repeats dedupe" do
      ctx = seed_with_gap!()
      insert_trait!(nil, "Dog", parent_trait_id: ctx.gap.id)

      assert {:ok, _} = Oracle.search_traits(ctx.grant, "do I own a dog?")
      assert {:ok, _} = Oracle.search_traits(ctx.grant, "dogs again")

      [suggestion] = Suggestions.list_pending_for_me_file(ctx.me_file.id)
      assert suggestion.source == "observed"
      assert suggestion.trait_id == ctx.gap.id

      # Two searches, two oracle events, still one suggestion.
      events = AccessLog.list_events_for_grant(ctx.grant.id)
      assert Enum.map(events, & &1.kind) |> Enum.sort() == ["oracle", "oracle"]
    end

    test "gaps on non-askable traits are skipped silently" do
      ctx = seed!(%{tier: 2, scope: %{}})
      empty = insert_trait!(ctx.demo, "Vehicle")

      assert {:ok, false} = Oracle.ask(ctx.grant, {:has_trait, empty.id})
      assert Suggestions.pending_count_for_me_file(ctx.me_file.id) == 0
    end
  end

  describe "lifecycle" do
    test "answering the trait accepts pending suggestions" do
      ctx = seed_with_gap!()
      {:ok, suggestion} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})

      assert Suggestions.pending_count_for_me_file(ctx.me_file.id) == 1
      assert 1 = Suggestions.accept_pending_for_trait(ctx.me_file.id, ctx.gap.id)

      reloaded = Repo.get!(Qlarius.MeCP.Suggestions.TagSuggestion, suggestion.id)
      assert reloaded.status == "accepted"
      assert Suggestions.pending_count_for_me_file(ctx.me_file.id) == 0
    end

    test "revoking a grant sweeps its pending suggestions" do
      ctx = seed_with_gap!()
      {:ok, _} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})

      {:ok, _} = Grants.revoke_grant(ctx.grant)
      assert Suggestions.pending_count_for_me_file(ctx.me_file.id) == 0
    end

    test "answering through the normal tag write path resolves the suggestion" do
      ctx = seed_with_gap!()
      {:ok, _} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})
      child = insert_trait!(nil, "Dog", parent_trait_id: ctx.gap.id)

      :ok =
        Qlarius.YouData.MeFiles.create_replace_mefile_tags(
          ctx.me_file.id,
          ctx.gap.id,
          [child.id],
          0
        )

      assert Suggestions.pending_count_for_me_file(ctx.me_file.id) == 0
    end

    test "suggested_traits gives one entry per trait, newest first, with its survey" do
      ctx = seed_with_gap!(survey: false)

      # Two gap traits in one survey stay separate entries.
      sibling =
        insert_trait!(ctx.lifestyle, "Ideal Vacation Activities #{System.unique_integer()}")

      sibling_question = make_askable_question!(sibling)
      gap_question = Repo.get_by!(Qlarius.YouData.Surveys.SurveyQuestion, trait_id: ctx.gap.id)

      survey =
        Repo.insert!(%Qlarius.YouData.Surveys.Survey{
          name: "Ideal Vacation/Getaway",
          active: true,
          created_by: 0,
          updated_by: 0
        })

      for {question, order} <- [{gap_question, 1}, {sibling_question, 2}] do
        Repo.insert!(%Qlarius.YouData.Surveys.SurveyQuestionSurvey{
          survey_question_id: question.id,
          survey_id: survey.id,
          display_order: order
        })
      end

      {:ok, first} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})
      {:ok, second} = Suggestions.create_suggestion(ctx.grant, sibling.id, %{})

      assert [newest, oldest] = Suggestions.suggested_traits_for_me_file(ctx.me_file.id)
      assert newest.suggestion.id == second.id
      assert newest.trait.id == sibling.id
      assert oldest.suggestion.id == first.id
      assert Enum.all?([newest, oldest], &(&1.survey.id == survey.id))
      assert newest.suggestion.grant.mecp_client.name == "Test Client"
      refute newest.update?

      assert Suggestions.suggested_trait_for_me_file(ctx.me_file.id, first.id).trait.id ==
               ctx.gap.id

      :ok = Suggestions.dismiss(second.id, ctx.me_file.id)
      assert [only] = Suggestions.suggested_traits_for_me_file(ctx.me_file.id)
      assert only.suggestion.id == first.id
      assert Suggestions.suggested_trait_for_me_file(ctx.me_file.id, second.id) == nil
    end

    test "suggested_trait_for_me_file only returns this MeFile's suggestions" do
      ctx = seed_with_gap!()
      {:ok, suggestion} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})
      other = Repo.insert!(%Qlarius.YouData.MeFiles.MeFile{})

      assert Suggestions.suggested_trait_for_me_file(other.id, suggestion.id) == nil
      assert Suggestions.suggested_trait_for_me_file(ctx.me_file.id, suggestion.id)
    end

    test "values from chat sort into new tag options, ones on file, and unmatched words" do
      ctx = seed_with_gap!()
      painting = insert_trait!(nil, "Painting", parent_trait_id: ctx.gap.id, display_order: 1)
      pottery = insert_trait!(nil, "Pottery", parent_trait_id: ctx.gap.id, display_order: 2)

      clay =
        insert_trait!(nil, "Sculpture", parent_trait_id: ctx.gap.id, display_order: 3)
        |> Ecto.Changeset.change(search_terms: ["clay"])
        |> Repo.update!()

      insert_tag!(ctx.me_file, painting, "Painting")

      {:ok, _} =
        Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{
          proposed_values: ["Painting", "pottery", "Clay", "Origami"]
        })

      assert [entry] = Suggestions.suggested_traits_for_me_file(ctx.me_file.id)
      assert Enum.map(entry.new_values, & &1.id) == [pottery.id, clay.id]
      assert entry.unmatched_values == ["Origami"]
      assert entry.update?
    end

    test "traits in no active survey are orphaned and refused" do
      ctx = seed_with_gap!(survey: false)

      # A question alone isn't enough
      assert {:error, :not_askable} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})

      # Nor is a question in an inactive survey
      ctx.gap
      |> then(&Repo.get_by!(SurveyQuestion, trait_id: &1.id))
      |> put_in_survey!(active: false)

      assert {:error, :not_askable} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})

      # And an observed gap on it queues nothing
      assert {:ok, false} = Qlarius.MeCP.Oracle.ask(ctx.grant, {:has_trait, ctx.gap.id})
      assert Suggestions.list_pending_for_me_file(ctx.me_file.id) == []
    end

    test "pending suggestions whose trait is later orphaned are left out of the Builder" do
      ctx = seed_with_gap!()
      {:ok, _} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})
      assert [_entry] = Suggestions.suggested_traits_for_me_file(ctx.me_file.id)

      # The gap's only survey is switched off: the trait is now inactive
      Repo.update_all(Survey, set: [active: false])

      assert Suggestions.list_pending_for_me_file(ctx.me_file.id) == []
      assert Suggestions.suggested_traits_for_me_file(ctx.me_file.id) == []
    end

    test "orphaned pending suggestions don't count against the grant's cap" do
      ctx = seed_with_gap!()

      for i <- 1..Suggestions.max_pending_per_grant() do
        trait =
          make_askable!(insert_trait!(ctx.lifestyle, "Filler #{i}-#{System.unique_integer()}"))

        {:ok, _} = Suggestions.create_suggestion(ctx.grant, trait.id, %{})
      end

      # Orphan all of them, then add one surveyed trait: room again
      Repo.update_all(Survey, set: [active: false])
      fresh = make_askable!(insert_trait!(ctx.lifestyle, "Fresh"))

      assert {:ok, %Qlarius.MeCP.Suggestions.TagSuggestion{}} =
               Suggestions.create_suggestion(ctx.grant, fresh.id, %{})
    end

    test "suggestions on already-tagged traits queue and mark the entry as an update" do
      ctx = seed_with_gap!(survey: false)
      pets_question = make_askable_question!(ctx.pets)
      gap_question = Repo.get_by!(SurveyQuestion, trait_id: ctx.gap.id)

      for {name, question} <- [{"Pets", pets_question}, {"New Topics", gap_question}] do
        survey =
          Repo.insert!(%Qlarius.YouData.Surveys.Survey{
            name: name,
            active: true,
            created_by: 0,
            updated_by: 0
          })

        Repo.insert!(%Qlarius.YouData.Surveys.SurveyQuestionSurvey{
          survey_question_id: question.id,
          survey_id: survey.id,
          display_order: 1
        })
      end

      # Pets already carries the seeded "Dog" tag: this is the "user said
      # something newer in chat" case, not a gap fill.
      assert {:ok, suggestion} =
               Suggestions.create_suggestion(ctx.grant, ctx.pets.id, %{
                 proposed_values: ["Dog", "Bird"],
                 reason: "Owner mentioned they recently got a dog."
               })

      assert suggestion.status == "pending"

      {:ok, _} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})

      entries = Suggestions.suggested_traits_for_me_file(ctx.me_file.id)
      update_entry = Enum.find(entries, & &1.update?)
      gap_entry = Enum.find(entries, &(not &1.update?))

      assert update_entry.trait.id == ctx.pets.id
      assert update_entry.suggestion.proposed_values == ["Dog", "Bird"]
      assert gap_entry.trait.id == ctx.gap.id
    end

    test "child-trait tags mark the parent anchor's entry as an update" do
      ctx = seed_with_gap!()
      child = insert_trait!(nil, "Cat", parent_trait_id: ctx.gap.id)
      insert_tag!(ctx.me_file, child, "Cat")

      {:ok, _} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{})

      assert [entry] = Suggestions.suggested_traits_for_me_file(ctx.me_file.id)
      assert entry.update?
    end

    test "list_pending_for_me_file preloads what the Builder needs" do
      ctx = seed_with_gap!()
      {:ok, _} = Suggestions.create_suggestion(ctx.grant, ctx.gap.id, %{reason: "why"})

      [suggestion] = Suggestions.list_pending_for_me_file(ctx.me_file.id)
      assert suggestion.trait.id == ctx.gap.id
      assert suggestion.trait.survey_question.text =~ "Question about"
      assert suggestion.grant.mecp_client.name == "Test Client"
    end
  end
end
