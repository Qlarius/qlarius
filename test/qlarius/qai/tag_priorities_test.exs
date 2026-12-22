defmodule Qlarius.Qai.TagPrioritiesTest do
  use Qlarius.DataCase, async: false

  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts.{Marketer, User}
  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Tools
  alias Qlarius.Qai.TagPriorities
  alias Qlarius.Repo

  alias Qlarius.Sponster.Campaigns.{
    Campaign,
    Target,
    TargetBand,
    TargetBandTraitGroup,
    TraitGroup
  }

  alias Qlarius.System, as: QlariusSystem
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.TagRecommendations.{History, Pause}
  alias Qlarius.YouData.Surveys.{Survey, SurveyQuestion, SurveyQuestionSurvey}

  setup do
    travel_cat = insert_category!("Travel #{System.unique_integer([:positive])}")
    essentials_cat = insert_category!("Essentials #{System.unique_integer([:positive])}")

    user =
      Repo.insert!(%User{
        alias: "prio_#{System.unique_integer([:positive])}",
        role: "user"
      })

    me_file = Repo.insert!(%MeFile{user_id: user.id})

    marketer =
      Repo.insert!(%Marketer{business_name: "Test Brand #{System.unique_integer([:positive])}"})

    {:ok, grant} = Qai.enable(me_file.id, user.id)

    {:ok, connection} =
      Messaging.upsert_connection(me_file.id, %{
        provider: "local",
        status: "active",
        connected_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    %{
      travel_cat: travel_cat,
      essentials_cat: essentials_cat,
      user: user,
      me_file: me_file,
      marketer: marketer,
      grant: grant,
      connection: connection
    }
  end

  describe "TagPriorities.unanswered_priority_traits/2" do
    test "ranks Strong Start Essentials first, then live-campaign include demand, then display_order; excludes draft/deactivated/anti/zip/out-of-scope",
         %{
           travel_cat: travel_cat,
           essentials_cat: essentials_cat,
           user: user,
           me_file: me_file,
           marketer: marketer
         } do
      plain =
        travel_cat
        |> insert_trait!("Plain Trait")
        |> set_order!(1)
        |> survey_trait!()

      demanded =
        travel_cat
        |> insert_trait!("Hot Campaign Trait")
        |> set_order!(20)
        |> survey_trait!()

      anti_only =
        travel_cat
        |> insert_trait!("Anti Only Trait")
        |> set_order!(2)
        |> survey_trait!()

      essential_1 =
        essentials_cat
        |> insert_trait!("Household Income")
        |> set_order!(50)

      essential_2 =
        essentials_cat
        |> insert_trait!("Marital Status")
        |> set_order!(60)

      essential_zip =
        essentials_cat
        |> insert_trait!("Home Zip Code")
        |> Ecto.Changeset.change(%{input_type: "single_select_zip"})
        |> Repo.update!()

      essentials_survey_id =
        create_survey_with_traits!("Strong Start Essentials", [
          {essential_1, 1},
          {essential_2, 2},
          {essential_zip, 3}
        ])

      QlariusSystem.set_global_variable("STRONG_START_SURVEY_ID", to_string(essentials_survey_id))

      # Live campaign targeting `demanded` (include) and `anti_only` (anti)
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      add_campaign_for_trait!(demanded.id, marketer.id, role: "include", live?: true, now: now)
      add_campaign_for_trait!(demanded.id, marketer.id, role: "include", live?: true, now: now)
      add_campaign_for_trait!(anti_only.id, marketer.id, role: "anti", live?: true, now: now)
      # Draft & deactivated campaigns on `plain` must NOT count
      add_campaign_for_trait!(plain.id, marketer.id, role: "include", live?: false, now: now)

      result =
        TagPriorities.unanswered_priority_traits(me_file.id,
          url_style: :relative,
          now: now,
          limit: 10
        )

      assert result.essentials_survey_id == essentials_survey_id
      assert result.essentials_survey_url == "/me_file_builder?survey_id=#{essentials_survey_id}"
      # All 3 Essentials traits (including zip) are still unanswered
      assert result.essentials_remaining_count == 3

      # Text-suggestable list excludes single_select_zip and orders:
      # Essentials (by survey order) -> Hot Campaign Trait (2 live campaigns) -> Plain/Anti by display_order
      names = Enum.map(result.traits, & &1.name)

      assert Enum.take(names, 3) == [
               "Household Income",
               "Marital Status",
               "Hot Campaign Trait"
             ]

      refute "Home Zip Code" in names

      hot = Enum.find(result.traits, &(&1.name == "Hot Campaign Trait"))
      assert hot.live_campaigns == 2
      refute hot.essential?

      plain_row = Enum.find(result.traits, &(&1.name == "Plain Trait"))
      assert plain_row.live_campaigns == 0

      anti_row = Enum.find(result.traits, &(&1.name == "Anti Only Trait"))
      assert anti_row.live_campaigns == 0

      # Grant scope restricts results to allowed categories
      {:ok, scoped_grant} = Qai.enable(me_file.id, user.id, %{category_ids: [travel_cat.id]})

      scoped =
        TagPriorities.unanswered_priority_traits(me_file.id,
          grant: scoped_grant,
          only_high_value: true,
          now: now
        )

      assert Enum.map(scoped.traits, & &1.name) == ["Hot Campaign Trait"]

      # Answering essential_1 drops it from unanswered list and decrements remaining count
      child = insert_trait!(nil, "$100k+", parent_trait_id: essential_1.id)
      insert_tag!(me_file, child, "$100k+")

      after_answer =
        TagPriorities.unanswered_priority_traits(me_file.id, only_high_value: true, now: now)

      assert after_answer.essentials_remaining_count == 2
      assert Enum.map(after_answer.traits, & &1.name) == ["Marital Status", "Hot Campaign Trait"]
    end
  end

  describe "Tools follow-up ranking and prompts" do
    test "favors high-value traits inside current category first, then Essentials when switching gears",
         %{
           travel_cat: travel_cat,
           essentials_cat: essentials_cat,
           user: user,
           me_file: me_file,
           marketer: marketer,
           grant: grant,
           connection: connection
         } do
      activities =
        travel_cat
        |> insert_trait!("Vacation Activities")
        |> set_order!(1)
        |> survey_trait!()

      low_prio_travel =
        travel_cat
        |> insert_trait!("Luggage Color")
        |> set_order!(2)
        |> survey_trait!()

      high_prio_travel =
        travel_cat
        |> insert_trait!("Vacation Budget")
        |> set_order!(50)
        |> survey_trait!()

      essential =
        essentials_cat
        |> insert_trait!("Education Level")
        |> set_order!(10)

      essentials_survey_id = create_survey_with_traits!("Essentials", [{essential, 1}])
      QlariusSystem.set_global_variable("STRONG_START_SURVEY_ID", to_string(essentials_survey_id))

      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      add_campaign_for_trait!(high_prio_travel.id, marketer.id,
        role: "include",
        live?: true,
        now: now
      )

      # Inside Travel category, live-campaign-targeted Vacation Budget ranks ahead of lower display_order Luggage Color
      assert {:same_context, category_name, ["Vacation Budget", "Luggage Color"]} =
               Tools.follow_up_context(me_file.id, activities.id, 2)

      assert category_name == travel_cat.name

      # Once Travel is finished, context switch favors Strong Start Essentials
      c1 = insert_trait!(nil, "Black", parent_trait_id: low_prio_travel.id)
      c2 = insert_trait!(nil, "Luxury", parent_trait_id: high_prio_travel.id)
      insert_tag!(me_file, c1, "Black")
      insert_tag!(me_file, c2, "Luxury")

      assert {:switch_context_essentials, ^category_name, ["Education Level"], survey_url} =
               Tools.follow_up_context(me_file.id, activities.id, 2)

      assert survey_url =~ "/go/survey/#{essentials_survey_id}"

      reply =
        Tools.format_fast_confirmation_reply(
          %{
            parent_id: activities.id,
            trait_name: activities.trait_name,
            names: "Spa",
            integrity_warning: nil
          },
          me_file.id
        )

      assert reply =~ "You're all set on #{travel_cat.name}"
      assert reply =~ "one of your Essentials tags?\n\n- Education Level\n\n"

      # get_suggested_tags tool and both system prompts surface Essentials + survey link
      handler = Tools.handler(user, me_file, grant, connection)
      {tool_text, false} = handler.("get_suggested_tags", %{})
      assert tool_text =~ "SUGGESTED NEXT TAGS"
      assert tool_text =~ "Education Level"
      assert tool_text =~ "/go/survey/#{essentials_survey_id}"

      {:ok, web_prompt} = Qai.system_prompt(grant)
      assert web_prompt =~ "SUGGESTED NEXT TAGS"
      assert web_prompt =~ "Education Level"
      assert web_prompt =~ "/me_file_builder?survey_id=#{essentials_survey_id}"

      {:ok, msg_prompt} = Qai.messages_system_prompt(grant)
      assert msg_prompt =~ "SUGGESTED NEXT TAGS"
      assert msg_prompt =~ "Education Level"
    end
  end

  describe "pacing" do
    setup %{travel_cat: travel_cat} do
      topics =
        for name <- ["Flights", "Hotels", "Trains", "Cruises"] do
          topic = travel_cat |> insert_trait!(name) |> survey_trait!()
          insert_trait!(nil, "#{name} yes", parent_trait_id: topic.id)
          topic
        end

      %{topics: topics}
    end

    test "the shared switch gives a menu of three, and counts each as shown", ctx do
      QlariusSystem.set_global_variable("MEFILE_SUGGESTIONS_QAI", "on")
      [flights | _] = ctx.topics

      reply = confirm(ctx, flights)
      choices = Regex.scan(~r/^- (.+)$/m, reply, capture: :all_but_first) |> List.flatten()

      assert length(choices) == 3
      assert reply =~ "in your MeFile.\n\n"
      assert reply =~ "\n\nReply with one, or say Done for now."

      shown = for t <- ctx.topics, t.trait_name in choices, do: t.id
      assert ctx.me_file.id |> History.by_trait() |> Map.keys() |> Enum.sort() == Enum.sort(shown)
    end

    test "later, not interested and done for today are all kept", ctx do
      [flights, hotels | _] = ctx.topics
      handler = Tools.handler(ctx.user, ctx.me_file, ctx.grant, ctx.connection)
      pace = &handler.("pace_tag_suggestions", &1)

      assert {_, false} = pace.(%{"action" => "later", "trait" => "Flights"})
      assert {_, false} = pace.(%{"action" => "not_interested", "trait" => "Hotels"})
      assert {_, true} = pace.(%{"action" => "later"})

      history = History.by_trait(ctx.me_file.id)
      assert history[flights.id].snooze_count == 1
      assert history[hotels.id].not_interested_at

      refute Pause.tagging_paused?(ctx.me_file.id)
      assert {_, false} = pace.(%{"action" => "done_for_today"})
      assert Pause.tagging_paused?(ctx.me_file.id)
    end

    test "a paused day drops the menu from replies and prompts", ctx do
      assert Tools.finish_tagging(ctx.user, ctx.me_file, ctx.grant, ctx.connection) =~
               "whenever you want"

      assert confirm(ctx, hd(ctx.topics)) == "Nice! Tagged Flights: Yes in your MeFile."

      {:ok, web} = Qai.system_prompt(ctx.grant)
      {:ok, messages} = Qai.messages_system_prompt(ctx.grant)

      for prompt <- [web, messages] do
        assert prompt =~ "TAG SUGGESTIONS PAUSED"
        refute prompt =~ "SUGGESTED NEXT TAGS ("
      end
    end

    test "only a plain sign-off ends tagging" do
      for text <- ["Done for now", "done for now!", "I'm done"], do: assert(Tools.done_for_now?(text))
      for text <- ["done", "I'm done with my commute tag", "no"], do: refute(Tools.done_for_now?(text))
    end

    defp confirm(ctx, topic) do
      Tools.format_fast_confirmation_reply(
        %{parent_id: topic.id, trait_name: topic.trait_name, names: "Yes", integrity_warning: nil},
        ctx.me_file.id
      )
    end
  end

  defp set_order!(trait, order) do
    trait |> Ecto.Changeset.change(display_order: order) |> Repo.update!()
  end

  defp create_survey_with_traits!(name, trait_orders) do
    survey = Repo.insert!(%Survey{name: name, active: true, created_by: 0, updated_by: 0})

    Enum.each(trait_orders, fn {trait, order} ->
      question =
        Repo.insert!(%SurveyQuestion{
          trait_id: trait.id,
          text: "Question for #{trait.trait_name}",
          active: "1",
          display_order: order,
          added_by: 0,
          modified_by: 0
        })

      Repo.insert!(%SurveyQuestionSurvey{
        survey_id: survey.id,
        survey_question_id: question.id,
        display_order: order
      })
    end)

    survey.id
  end

  defp add_campaign_for_trait!(parent_trait_id, marketer_id, opts) do
    role = Keyword.fetch!(opts, :role)
    live? = Keyword.fetch!(opts, :live?)
    now = Keyword.fetch!(opts, :now)

    target =
      Repo.insert!(%Target{
        title: "Target #{System.unique_integer([:positive])}",
        marketer_id: marketer_id
      })

    band = Repo.insert!(%TargetBand{target_id: target.id, tier: 0})

    group =
      Repo.insert!(%TraitGroup{
        title: "Group #{System.unique_integer([:positive])}",
        parent_trait_id: parent_trait_id,
        marketer_id: marketer_id,
        role: role
      })

    Repo.insert!(%TargetBandTraitGroup{target_band_id: band.id, trait_group_id: group.id})

    launched_at = if live?, do: NaiveDateTime.add(now, -3600, :second), else: nil

    Repo.insert!(%Campaign{
      title: "Camp #{System.unique_integer([:positive])}",
      marketer_id: marketer_id,
      target_id: target.id,
      launched_at: launched_at,
      start_date: NaiveDateTime.add(now, -7200, :second),
      end_date: NaiveDateTime.add(now, 86_400, :second)
    })
  end
end
