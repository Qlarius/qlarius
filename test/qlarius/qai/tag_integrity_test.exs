defmodule Qlarius.Qai.TagIntegrityTest do
  use Qlarius.DataCase, async: false

  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts.{Acknowledgements, User}
  alias Qlarius.MeCP.Suggestions
  alias Qlarius.MeCP.Suggestions.TagSuggestion
  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Tools
  alias Qlarius.Qai.{Onboarding, Sessions, TagIntegrity, TagPolicy, TagPriorities}
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.{MeFile, MeFileTag}
  alias Qlarius.YouData.QualityConfirmations
  alias Qlarius.YouData.TagQuality
  alias Qlarius.YouData.TraitRelationships

  setup do
    category = insert_category!("Travel & Vacation #{System.unique_integer([:positive])}")
    other_category = insert_category!("Lifestyle #{System.unique_integer([:positive])}")

    user =
      Repo.insert!(%User{
        alias: "tester_#{System.unique_integer([:positive])}",
        role: "user"
      })

    me_file = Repo.insert!(%MeFile{user_id: user.id})
    {:ok, grant} = Qai.enable(me_file.id, user.id)

    {:ok, connection} =
      Messaging.upsert_connection(me_file.id, %{
        provider: "local",
        status: "active",
        connected_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    %{
      category: category,
      other_category: other_category,
      user: user,
      me_file: me_file,
      grant: grant,
      connection: connection
    }
  end

  describe "sensitive topic handoff" do
    test "only Qai's own switch expands both prompts and prior replies are not replayed after closing it",
         %{category: cat, user: user, me_file: mf, grant: grant} do
      parent = parent!(cat, "Private topic", %{sensitivity_score: 2})
      tag_days_ago!(mf, child!(parent, "Private answer"), 1)
      owner = %Qlarius.Accounts.Scope{true_user: user, user: user}
      other = insert_grant!(mf, insert_client!(), %{user_id: user.id})

      {:ok, _} = Qlarius.MeCP.Grants.set_include_very_personal(owner, other.id, true)
      assert {:ok, web} = Qai.system_prompt(grant)
      refute web =~ "Private answer"
      assert {:degraded, _, :out_of_scope} = Qai.system_prompt(other)

      {:ok, _} = Qlarius.MeCP.Grants.set_include_very_personal(owner, grant.id, true)
      assert {:ok, web} = Qai.system_prompt(grant)
      assert {:ok, texts} = Qai.messages_system_prompt(grant)
      assert web =~ "Private answer"
      assert texts =~ "Private answer"

      {:ok, session} = Sessions.create_session(mf.id)
      context = TagPolicy.reply_context(grant)
      {:ok, _} = Sessions.add_message(session, "assistant", "Private answer", metadata: context)
      turns = Sessions.list_messages(session.id)
      assert [_] = TagPolicy.for_model(turns, context)
      assert [] == TagPolicy.for_model(turns, TagPolicy.reply_context(other))

      {:ok, _} = Qlarius.MeCP.Grants.set_include_very_personal(owner, grant.id, false)
      assert [] == TagPolicy.for_model(turns, TagPolicy.reply_context(grant))
      assert {:ok, texts} = Qai.messages_system_prompt(grant)
      refute texts =~ "Private answer"
    end

    test "web and Messages route proposals to Builder until the notice has been seen",
         %{category: cat, user: user, me_file: mf, grant: grant, connection: conn} do
      parent = parent!(cat, "Sensitive topic", %{sensitivity_score: 1}) |> survey_trait!()
      child = child!(parent, "Sensitive answer")
      web = Qai.tool_handler(grant)
      messages = Tools.handler(user, mf, grant, conn)
      input = %{"trait" => parent.trait_name, "values" => [child.trait_name]}

      assert {link, :handoff} = web.("suggest_tag", Map.put(input, "trait_id", child.id))
      assert link =~ "/me_file_builder?trait_id=#{parent.id}"
      assert {_, :handoff} = web.("search_traits", %{"query" => "sensitiv"})
      assert {text, :handoff} = messages.("propose_tag", input)
      assert text =~ "/go/trait/#{parent.id}"
      refute text =~ child.trait_name
      assert {_, false} = messages.("propose_tag", %{input | "values" => ["Prefer not to say"]})
      assert Tools.negative_confirmation?("Prefer not to say")
      refute Repo.get_by(TagSuggestion, me_file_id: mf.id)
      refute Repo.reload!(conn).pending_tag_proposal
      refute Acknowledgements.notice_seen?(mf.id)

      {:ok, _} = Acknowledgements.record_notice(mf.id, user.id, "me_file_builder")
      assert {_, false} = messages.("propose_tag", input)

      assert {:ok, %{kind: :tag_update}} =
               Tools.commit_pending_tag_proposal(user, mf, grant, conn)

      assert Repo.get_by(MeFileTag, me_file_id: mf.id, trait_id: child.id)
    end

    test "confirm_tag_quality and fast confirmations recheck a queued trait",
         %{category: cat, user: user, me_file: mf, grant: grant, connection: conn} do
      parent = parent!(cat, "Newly sensitive", %{ideal_max_tags: 1, hard_max_tags: 4})
      Enum.each(["First", "Second"], &tag_days_ago!(mf, child!(parent, &1), 4))
      handler = Tools.handler(user, mf, grant, conn, latest_user_message: "Confirm all")
      {_, false} = handler.("get_integrity_warnings", %{"trait" => parent.trait_name})
      proposal = Repo.reload!(conn).pending_tag_proposal
      assert proposal["kind"] == "confirm_count"
      parent |> Ecto.Changeset.change(sensitivity_score: 1) |> Repo.update!()

      assert {text, :handoff} =
               handler.("confirm_tag_quality", %{
                 "trait" => parent.trait_name,
                 "action" => "confirm_count"
               })

      assert text =~ "/go/trait/#{parent.id}"
      assert is_nil(Repo.reload!(conn).pending_tag_proposal)
      {:ok, _} = Messaging.update_connection(conn, %{pending_tag_proposal: proposal})
      id = parent.id
      assert {:builder, ^id} = Tools.commit_pending_tag_proposal(user, mf, grant, conn)
      assert TagQuality.for_me_file(mf.id)[id].status == :yellow
    end

    test "a reclassified topic is absent from tools, warnings, cached proposals, history and both prompts",
         %{category: cat, user: user, me_file: mf, grant: grant, connection: conn} do
      {:ok, _} = Acknowledgements.record_notice(mf.id, user.id, "me_file_builder")
      private = parent!(cat, "Hidden Topic", %{stale_days: 1}) |> survey_trait!()
      hidden = child!(private, "Hidden Answer")
      visible = parent!(cat, "Visible Topic", %{})
      shown = child!(visible, "Visible Answer")

      {:ok, _} =
        Suggestions.create_suggestion(grant, private.id, %{proposed_values: [hidden.trait_name]})

      {:ok, session} = Sessions.create_session(mf.id, %{title: "Hidden Topic update"})
      {:ok, _} = Sessions.add_message(session, "assistant", "Tagged Hidden Topic: Hidden Answer")
      {:ok, _} = Sessions.add_message(session, "assistant", "You chose Hidden Answer.")

      {:ok, rel} =
        TraitRelationships.create(%{
          trait_id: shown.id,
          related_trait_id: hidden.id,
          kind: "conflicts",
          severity: "soft",
          note: "Visible Answer can't be combined with Hidden Answer."
        })

      tag_days_ago!(mf, shown, 4)
      tag_days_ago!(mf, hidden, 4)
      private |> Ecto.Changeset.change(sensitivity_score: 2) |> Repo.update!()

      proposal = %{
        "kind" => "confirm_conflict",
        "trait_name" => visible.trait_name,
        "trait_id" => visible.id,
        "relationship_ids" => [rel.id],
        "summary" => "Hidden Answer",
        "proposed_at" => DateTime.to_iso8601(DateTime.utc_now())
      }

      {:ok, _} = Messaging.update_connection(conn, %{pending_tag_proposal: proposal})

      assert [] == TagIntegrity.warnings_for_me_file(mf.id)
      assert [] == Tools.pending_suggested_trait_names(mf.id)
      assert 1 == Onboarding.answered_parent_trait_count(mf.id)
      refute hd(Sessions.list_messages(session.id)).content =~ "Hidden"
      refute hd(Sessions.list_sessions(mf.id)).title
      {:ok, _} = Sessions.add_message(session, "user", "New turn")

      assert [%{content: "New turn"}] =
               session.id |> Sessions.list_recent_messages() |> TagPolicy.for_model()

      {:ok, web} = Qai.system_prompt(grant)
      {:ok, messages} = Qai.messages_system_prompt(grant, pending_tag_proposal: proposal)

      for prompt <- [web, messages] do
        refute prompt =~ "Hidden Topic"
        refute prompt =~ "Hidden Answer"
        refute prompt =~ "PENDING INTEGRITY CONFIRMATION (CONFLICT)"
      end

      handler = Tools.handler(user, mf, grant, conn, latest_user_message: "Confirm both")

      assert {_, :handoff} =
               handler.("confirm_tag_quality", %{
                 "trait" => visible.trait_name,
                 "action" => "confirm_conflict",
                 "relationship_ids" => [rel.id]
               })

      assert TagQuality.for_me_file(mf.id)[visible.id].status == :yellow

      for name <- ~w(get_trait_options get_integrity_warnings propose_tag ask_me) do
        assert {text, :handoff} =
                 handler.(name, %{"trait" => private.trait_name, "values" => ["Hidden Answer"]})

        assert text =~ "/go/trait/#{private.id}"
        refute text =~ "Hidden"
      end
    end

    test "unanswered private topics stay out of priorities, requires notes and next-trait hints",
         %{category: cat, user: user, me_file: mf, grant: grant, connection: conn} do
      private = parent!(cat, "Private Next", %{sensitivity_score: 2}) |> survey_trait!()
      hidden = child!(private, "Private companion")
      visible = parent!(cat, "Visible Next", %{}) |> survey_trait!()
      shown = child!(visible, "Public answer")

      {:ok, _} =
        TraitRelationships.create(%{
          trait_id: shown.id,
          related_trait_id: hidden.id,
          kind: "requires",
          severity: "soft",
          note: "Usually comes with Private companion"
        })

      handler = Tools.handler(user, mf, grant, conn)

      assert {_, false} =
               handler.("propose_tag", %{
                 "trait" => visible.trait_name,
                 "values" => [shown.trait_name],
                 "next_trait" => private.trait_name
               })

      refute Repo.reload!(conn).pending_tag_proposal["next_trait"]
      {:ok, result} = Tools.commit_pending_tag_proposal(user, mf, grant, conn)
      refute Tools.format_fast_confirmation_reply(result, mf.id) =~ "Private"
      assert [] == TagIntegrity.warnings_for_me_file(mf.id)
      priorities = TagPriorities.unanswered_priority_traits(mf.id, limit: :all)
      refute Enum.any?(priorities.traits, &(&1.id == private.id))
    end
  end

  describe "TagIntegrity.warnings_for_me_file/2" do
    test "detects stale, expired, count, and conflict warnings, sorts red first, and respects grant scope",
         %{
           category: category,
           other_category: other_category,
           me_file: me_file,
           user: user
         } do
      stale_parent = parent!(category, "Vacation Style", %{stale_days: 30, expired_days: 90})
      stale_child = child!(stale_parent, "Relaxed")

      expired_parent =
        parent!(category, "Travel Budget", %{stale_days: 30, expired_days: 60})

      expired_child = child!(expired_parent, "Moderate")

      over_parent =
        parent!(other_category, "Favorite Hobbies", %{ideal_max_tags: 2, hard_max_tags: 4})

      h1 = child!(over_parent, "Hiking")
      h2 = child!(over_parent, "Cycling")
      h3 = child!(over_parent, "Cooking")

      tag_days_ago!(me_file, stale_child, 45)
      tag_days_ago!(me_file, expired_child, 120)
      Enum.each([h1, h2, h3], &tag_days_ago!(me_file, &1, 5))

      all_warnings = TagIntegrity.warnings_for_me_file(me_file.id, url_style: :relative)

      assert Enum.map(all_warnings, &{&1.trait_name, &1.status, &1.check}) == [
               {"Travel Budget", :red, :expired},
               {"Favorite Hobbies", :yellow, :count},
               {"Vacation Style", :yellow, :stale}
             ]

      hobbies_warning = Enum.find(all_warnings, &(&1.trait_name == "Favorite Hobbies"))
      assert hobbies_warning.confirmable?
      assert hobbies_warning.value_count == 3
      assert hobbies_warning.count_limit == 2
      assert hobbies_warning.builder_url == "/me_file_builder?trait_id=#{over_parent.id}"

      {:ok, scoped_grant} = Qai.enable(me_file.id, user.id, %{category_ids: [category.id]})
      scoped = TagIntegrity.warnings_for_me_file(me_file.id, grant: scoped_grant)
      assert Enum.map(scoped, & &1.trait_name) == ["Travel Budget", "Vacation Style"]

      # Confirmed count warnings are excluded from actionable warnings
      assert :ok = QualityConfirmations.confirm(me_file.id, "count", over_parent.id)
      after_confirm = TagIntegrity.warnings_for_me_file(me_file.id)
      refute Enum.any?(after_confirm, &(&1.trait_name == "Favorite Hobbies"))
    end
  end

  describe "post-update integrity circle-back and zero-LLM confirmation" do
    test "flags over-tagged trait after confirmed update, queues confirm_count, and confirms on 'Confirm all'",
         %{
           category: category,
           user: user,
           me_file: me_file,
           grant: grant,
           connection: connection
         } do
      parent =
        parent!(category, "Ideal Vacation: Accommodations", %{
          ideal_max_tags: 2,
          hard_max_tags: 4
        })

      c1 = child!(parent, "Luxury hotel")
      c2 = child!(parent, "Lodge")
      c3 = child!(parent, "Bed & Breakfast")

      handler = Tools.handler(user, me_file, grant, connection)

      {propose_text, false} =
        handler.("propose_tag", %{
          "trait" => parent.trait_name,
          "values" => [c1.trait_name, c2.trait_name, c3.trait_name],
          "reason" => "User listed 3 accommodation types."
        })

      assert propose_text =~ "Queued tag proposal"

      # User confirms the tag update ("yes add it")
      conn_after_propose = Messaging.get_connection_by_me_file(me_file.id)

      assert Tools.confirms_pending_proposal?(
               conn_after_propose.pending_tag_proposal,
               "yes add it"
             )

      {:ok, commit_result} =
        Tools.commit_pending_tag_proposal(user, me_file, grant, conn_after_propose)

      assert commit_result.kind == :tag_update
      assert commit_result.integrity_warning.check == :count
      assert commit_result.integrity_warning.value_count == 3
      assert commit_result.integrity_warning.count_limit == 2

      reply = Tools.format_fast_confirmation_reply(commit_result, me_file.id)
      assert reply =~ "Tagged Ideal Vacation: Accommodations"
      assert reply =~ "advertisers may skip"
      assert reply =~ "Confirm all"
      assert reply =~ "/go/trait/#{parent.id}"

      # Follow-up pending_tag_proposal is queued as confirm_count
      conn_after_commit = Messaging.get_connection_by_me_file(me_file.id)
      assert conn_after_commit.pending_tag_proposal["kind"] == "confirm_count"
      assert conn_after_commit.pending_tag_proposal["trait_id"] == parent.id

      # Trimming reply does NOT trigger confirm_all fast path
      refute Tools.confirms_pending_proposal?(
               conn_after_commit.pending_tag_proposal,
               "just keep Luxury hotel and Lodge"
             )

      # "Confirm all" triggers fast path and persists a real QualityConfirmation
      assert Tools.confirms_pending_proposal?(
               conn_after_commit.pending_tag_proposal,
               "Confirm all"
             )

      {:ok, quality_result} =
        Tools.commit_pending_tag_proposal(user, me_file, grant, conn_after_commit)

      assert quality_result.kind == :confirm_count
      assert quality_result.count == 3

      quality_reply = Tools.format_fast_confirmation_reply(quality_result, me_file.id)
      assert quality_reply =~ "Confirmed"
      assert quality_reply =~ "equal priority"

      assert is_nil(Messaging.get_connection_by_me_file(me_file.id).pending_tag_proposal)
      assert TagQuality.for_me_file(me_file.id)[parent.id].status == :green
      assert TagIntegrity.warnings_for_me_file(me_file.id, trait_id: parent.id) == []
    end

    test "allows proposing unchanged values for a stale tag and refreshes added_date on confirmation",
         %{
           category: category,
           user: user,
           me_file: me_file,
           grant: grant,
           connection: connection
         } do
      parent = parent!(category, "Preferred Climate", %{stale_days: 30, expired_days: 90})
      warm = child!(parent, "Warm climate")
      tag_days_ago!(me_file, warm, 45)

      assert TagQuality.for_me_file(me_file.id)[parent.id].status == :yellow
      assert TagIntegrity.stale_or_expired?(me_file.id, parent.id)

      handler = Tools.handler(user, me_file, grant, connection)

      {propose_text, false} =
        handler.("propose_tag", %{
          "trait" => parent.trait_name,
          "values" => [warm.trait_name],
          "reason" => "Refreshing stale climate tag."
        })

      assert propose_text =~ "Queued stale-tag refresh"

      conn_pending = Messaging.get_connection_by_me_file(me_file.id)
      assert conn_pending.pending_tag_proposal["kind"] == "refresh_stale"

      assert Tools.confirms_pending_proposal?(
               conn_pending.pending_tag_proposal,
               "yes refresh it"
             )

      {:ok, result} = Tools.commit_pending_tag_proposal(user, me_file, grant, conn_pending)
      assert result.kind == :refresh_stale
      assert is_nil(result.integrity_warning)
      assert TagQuality.for_me_file(me_file.id)[parent.id].status == :green
    end

    test "get_integrity_warnings and confirm_tag_quality handle conflicts and guard unconfirmed calls",
         %{
           category: category,
           user: user,
           me_file: me_file,
           grant: grant,
           connection: connection
         } do
      parent_a = parent!(category, "Home Ownership", %{})
      owns = child!(parent_a, "Own")

      parent_b = parent!(category, "Rent Payment", %{})
      rents = child!(parent_b, "Monthly rent")

      {:ok, _rel} =
        TraitRelationships.create(%{
          trait_id: owns.id,
          related_trait_id: rents.id,
          kind: "conflicts",
          severity: "soft",
          note: "Own can't be combined with Monthly rent."
        })

      tag_days_ago!(me_file, owns, 5)
      tag_days_ago!(me_file, rents, 5)

      handler_unconfirmed =
        Tools.handler(user, me_file, grant, connection,
          latest_user_message: "what warnings do I have?"
        )

      {warnings_text, false} = handler_unconfirmed.("get_integrity_warnings", %{})
      assert warnings_text =~ "MEFILE INTEGRITY WARNINGS"
      assert warnings_text =~ "Home Ownership"
      assert warnings_text =~ "/go/review"

      # Must refuse confirm_tag_quality without explicit confirmation
      {err_text, true} =
        handler_unconfirmed.("confirm_tag_quality", %{
          "action" => "confirm_conflict",
          "trait" => parent_a.trait_name
        })

      assert err_text =~ "did not explicitly confirm"

      # Must refuse confirm_tag_quality even with "confirm both" if no matching
      # pending integrity proposal was queued for that trait
      handler_confirmed =
        Tools.handler(user, me_file, grant, connection, latest_user_message: "confirm both")

      {no_pending_err, true} =
        handler_confirmed.("confirm_tag_quality", %{
          "action" => "confirm_conflict",
          "trait" => parent_a.trait_name
        })

      assert no_pending_err =~ "No fresh pending integrity confirmation"

      # Queueing the trait warning via get_integrity_warnings(trait: ...) then
      # allows explicit confirmation to succeed
      {_trait_warnings, false} =
        handler_unconfirmed.("get_integrity_warnings", %{"trait" => parent_a.trait_name})

      {ok_text, false} =
        handler_confirmed.("confirm_tag_quality", %{
          "action" => "confirm_conflict",
          "trait" => parent_a.trait_name
        })

      assert ok_text =~ "Confirmed the flagged combination"
      assert TagQuality.for_me_file(me_file.id)[parent_a.id].status == :green
    end
  end

  describe "system prompts include integrity warnings and in-app handoff links" do
    test "both Qai.system_prompt/2 and Qai.messages_system_prompt/2 include MEFILE INTEGRITY WARNINGS",
         %{
           category: category,
           me_file: me_file,
           grant: grant
         } do
      parent = parent!(category, "Dining Frequency", %{stale_days: 15, expired_days: 40})
      child = child!(parent, "Weekly")
      tag_days_ago!(me_file, child, 60)

      {:ok, web_prompt} = Qai.system_prompt(grant)
      assert web_prompt =~ "MEFILE INTEGRITY WARNINGS"
      assert web_prompt =~ "Dining Frequency"
      assert web_prompt =~ "/me_file?status=red"
      assert web_prompt =~ "/me_file_builder?trait_id=#{parent.id}"

      {:ok, msg_prompt} =
        Qai.messages_system_prompt(grant,
          pending_tag_proposal: %{
            "kind" => "confirm_count",
            "trait_id" => parent.id,
            "trait_name" => parent.trait_name,
            "count" => 6,
            "limit" => 3,
            "builder_url" => "https://qadabra.app/me_file_builder?q=Dining+Frequency"
          }
        )

      assert msg_prompt =~ "PENDING INTEGRITY CONFIRMATION (TOO MANY TAGS)"
      assert msg_prompt =~ "MEFILE INTEGRITY WARNINGS"
      assert msg_prompt =~ TagIntegrity.public_url("/go/warnings")
      assert msg_prompt =~ "IN-APP HANDOFF"
    end
  end

  describe "context-first follow-up suggestions" do
    test "stays in the current category before offering to switch gears to other categories", %{
      category: travel_cat,
      other_category: work_cat,
      me_file: me_file,
      grant: grant
    } do
      activities = parent!(travel_cat, "Ideal Vacation: Activities", %{})
      destinations = parent!(travel_cat, "Ideal Vacation: Destinations", %{})
      industry = parent!(work_cat, "Industry (NAICS)", %{})

      survey_trait!(destinations)
      survey_trait!(industry)

      # Pending suggestion in BOTH the same category and an unrelated category
      {:ok, _} =
        Qlarius.MeCP.Suggestions.create_suggestion(grant, industry.id, %{
          proposed_values: ["Software"],
          reason: "Unrelated work suggestion"
        })

      {:ok, _} =
        Qlarius.MeCP.Suggestions.create_suggestion(grant, destinations.id, %{
          proposed_values: ["Hawaii"],
          reason: "Related travel suggestion"
        })

      # While another trait exists in Travel, NEVER mix in Industry (NAICS)
      assert {:same_context, category_name, ["Ideal Vacation: Destinations"]} =
               Tools.follow_up_context(me_file.id, activities.id, 2)

      assert category_name == travel_cat.name

      same_reply =
        Tools.format_fast_confirmation_reply(
          %{
            parent_id: activities.id,
            trait_name: activities.trait_name,
            names: "Spa",
            integrity_warning: nil
          },
          me_file.id
        )

      assert same_reply =~ "While we're on #{travel_cat.name}"
      assert same_reply =~ "Ideal Vacation: Destinations"
      refute same_reply =~ "Industry (NAICS)"
      refute same_reply =~ "shopping needs"

      # Once Travel has no remaining unanswered traits, cleanly offer to switch gears
      dest_child = child!(destinations, "Hawaii")
      tag_days_ago!(me_file, dest_child, 1)

      Qlarius.MeCP.Suggestions.accept_pending_for_trait(me_file.id, destinations.id)

      assert {:switch_context_suggestions, ^category_name, ["Industry (NAICS)"]} =
               Tools.follow_up_context(me_file.id, activities.id, 2)

      switch_reply =
        Tools.format_fast_confirmation_reply(
          %{
            parent_id: activities.id,
            trait_name: activities.trait_name,
            names: "Spa",
            integrity_warning: nil
          },
          me_file.id
        )

      assert switch_reply =~ "Looks like you're all set on #{travel_cat.name}"
      assert switch_reply =~ "switching gears to Industry (NAICS)"
    end
  end

  defp parent!(category, name, attrs) do
    category
    |> insert_trait!(name)
    |> Ecto.Changeset.change(Map.merge(%{input_type: "multi_select"}, attrs))
    |> Repo.update!()
  end

  defp child!(parent, name, attrs \\ %{}) do
    nil
    |> insert_trait!(name, parent_trait_id: parent.id)
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
  end

  defp tag_days_ago!(me_file, trait, days_ago) do
    tag = insert_tag!(me_file, trait, trait.trait_name)

    added =
      DateTime.utc_now()
      |> DateTime.to_date()
      |> Date.add(-days_ago)
      |> NaiveDateTime.new!(~T[08:00:00])

    tag |> Ecto.Changeset.change(added_date: added) |> Repo.update!()
  end
end
