defmodule Qlarius.Qai.TagIntegrityTest do
  use Qlarius.DataCase, async: false

  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts.User
  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Tools
  alias Qlarius.Qai.TagIntegrity
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile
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
