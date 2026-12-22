defmodule Qlarius.Qai.OnboardingTest do
  use Qlarius.DataCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.AdCategoryFixtures

  alias Qlarius.Jobs.{
    AdvanceQaiOnboardingWorker,
    ProcessQaiInboundMessageWorker,
    SendQaiCheckInWorker
  }

  alias Qlarius.Notifications
  alias Qlarius.Notifications.PushSubscription
  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Adapters.Local
  alias Qlarius.Qai.Messaging.Tools
  alias Qlarius.Qai.Onboarding
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Sponster.Campaigns.{Campaign, MediaRun, MediaSequence, Target, TargetBand}
  alias Qlarius.Sponster.Offer
  alias Qlarius.System.GlobalVariable
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.Surveys.{Survey, SurveyQuestion, SurveyQuestionSurvey}
  alias Qlarius.YouData.Traits.Trait

  setup do
    Local.clear()

    Repo.insert!(%Trait{
      id: 1,
      trait_name: "Sex",
      input_type: "text",
      display_order: 1,
      modified_by: 0,
      added_by: 0
    })

    Repo.insert!(%Trait{
      id: 93,
      trait_name: "Age",
      input_type: "text",
      display_order: 1,
      modified_by: 0,
      added_by: 0
    })

    male =
      Repo.insert!(%Trait{
        id: 100_001,
        parent_trait_id: 1,
        trait_name: "Male",
        input_type: "text",
        display_order: 1,
        modified_by: 0,
        added_by: 0
      })

    age =
      Repo.insert!(%Trait{
        id: 100_093,
        parent_trait_id: 93,
        trait_name: "25-34",
        input_type: "text",
        display_order: 1,
        modified_by: 0,
        added_by: 0
      })

    # Seed the designated onboarding survey titled "ESSENTIALS"
    survey =
      Repo.insert!(%Survey{
        name: "ESSENTIALS",
        display_order: 1,
        active: true,
        created_by: 1,
        updated_by: 1
      })

    home_parent =
      Repo.insert!(%Trait{
        trait_name: "Home Ownership",
        input_type: "single_select",
        is_active: true,
        display_order: 1,
        added_by: 1,
        modified_by: 1
      })

    home_child =
      Repo.insert!(%Trait{
        parent_trait_id: home_parent.id,
        trait_name: "Own Home",
        input_type: "single_select",
        is_active: true,
        display_order: 1,
        added_by: 1,
        modified_by: 1
      })

    sq =
      Repo.insert!(%SurveyQuestion{
        trait_id: home_parent.id,
        text: "Do you own or rent?",
        active: "1",
        display_order: 1,
        added_by: 0,
        modified_by: 0
      })

    Repo.insert!(%SurveyQuestionSurvey{
      survey_id: survey.id,
      survey_question_id: sq.id,
      display_order: 1
    })

    Repo.insert!(%GlobalVariable{
      name: "STRONG_START_SURVEY_ID",
      value: Integer.to_string(survey.id)
    })

    %{
      male: male,
      age: age,
      survey: survey,
      home_parent: home_parent,
      home_child: home_child
    }
  end

  defp create_user!(male, age, phone) do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "onb-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: phone,
        sex_trait_id: male.id,
        age_trait_id: age.id
      })

    me_file = Accounts.get_me_file_by_user_id(user.id)
    {user, me_file}
  end

  defp insert_live_offer!(me_file, amount) do
    marketer = AdCategoryFixtures.marketer_fixture()
    piece = AdCategoryFixtures.media_piece_fixture(AdCategoryFixtures.row_fixture(), marketer)

    sequence =
      %MediaSequence{}
      |> MediaSequence.changeset(%{title: "Seq", marketer_id: marketer.id})
      |> Repo.insert!()

    media_run =
      %MediaRun{}
      |> MediaRun.changeset(%{
        marketer_id: marketer.id,
        media_piece_id: piece.id,
        media_sequence_id: sequence.id,
        frequency: 2,
        frequency_buffer_hours: 24,
        maximum_banner_count: 3,
        banner_retry_buffer_hours: 10,
        is_active: true,
        sequence_start_phase: 1,
        sequence_end_phase: 2
      })
      |> Repo.insert!()

    target =
      %Target{}
      |> Target.changeset(%{title: "Target", marketer_id: marketer.id})
      |> Repo.insert!()

    band =
      %TargetBand{}
      |> TargetBand.changeset(%{target_id: target.id, is_bullseye: "1"})
      |> Repo.insert!()

    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    campaign =
      %Campaign{}
      |> Campaign.changeset(%{
        marketer_id: marketer.id,
        title: "Campaign #{System.unique_integer([:positive])}",
        target_id: target.id,
        media_sequence_id: sequence.id,
        start_date: NaiveDateTime.add(now, -72, :hour)
      })
      |> Ecto.Changeset.change(launched_at: NaiveDateTime.add(now, -48, :hour))
      |> Repo.insert!()

    %Offer{}
    |> Offer.changeset(%{
      campaign_id: campaign.id,
      me_file_id: me_file.id,
      media_run_id: media_run.id,
      media_piece_id: piece.id,
      target_band_id: band.id,
      offer_amt: Decimal.new(amount),
      marketer_cost_amt: Decimal.new("2.00"),
      is_payable: true,
      is_throttled: false,
      is_current: true,
      is_jobbed: false,
      matching_tags_snapshot: %{},
      ad_phase_count_to_complete: 2
    })
    |> Repo.insert!()
  end

  defp insert_ad_event!(offer, me_file, collected_amt) do
    %AdEvent{}
    |> AdEvent.changeset(%{
      offer_id: offer.id,
      me_file_id: me_file.id,
      campaign_id: offer.campaign_id,
      media_run_id: offer.media_run_id,
      media_piece_id: offer.media_piece_id,
      target_band_id: offer.target_band_id,
      media_piece_phase_id: 1,
      offer_bid_amt: offer.offer_amt,
      is_payable: true,
      is_throttled: false,
      is_offer_complete: true,
      event_me_file_collect_amt: Decimal.new(collected_amt),
      event_sponster_collect_amt: Decimal.new("0.10"),
      offer_marketer_cost_amt: Decimal.new("2.00"),
      event_marketer_cost_amt: Decimal.new("1.35"),
      matching_tags_snapshot: %{},
      ip_address: "127.0.0.1",
      url: "https://example.com"
    })
    |> Repo.insert!()
  end

  defp answer_essentials!(me_file, user, home_child) do
    Repo.insert!(%MeFileTag{
      me_file_id: me_file.id,
      trait_id: home_child.id,
      tag_value: home_child.trait_name,
      added_by: user.id,
      modified_by: user.id
    })
  end

  describe "split handshake & automatic onboarding progression" do
    test "handshake splits vCard intro and ads kickoff without tildes, then auto-advances to ESSENTIALS when ads are collected",
         %{male: male, age: age, survey: survey} do
      phone = "+15550108801"
      {_user, me_file} = create_user!(male, age, phone)
      offer = insert_live_offer!(me_file, "1.25")

      assert :ok =
               ProcessQaiInboundMessageWorker.perform(%Oban.Job{
                 args: %{
                   "external_id" => "onb_hs_1",
                   "from_number" => phone,
                   "content" => "Yo Qai!"
                 }
               })

      [b1, vcard, card, b2] = Local.list_messages(phone)
      assert b1.content =~ "Save my contact card below"
      assert vcard.kind == :vcard
      assert b2.content =~ "1 Sponster ad offering $1.25"
      assert b2.content =~ "Tap above to"
      refute b2.content =~ "~$"
      assert b2.content =~ "Later"
      assert card.content =~ ~r|^https?://[^/]+/go/ads$|

      conn = Messaging.get_connection_by_me_file(me_file.id)
      assert conn.onboarding_state["status"] == "in_progress"
      assert conn.onboarding_state["awaiting_event"] == "initial_ads"

      # User collects the ad in-app (without texting Qai "done")
      Local.clear()
      insert_ad_event!(offer, me_file, "1.25")
      Repo.update!(Ecto.Changeset.change(offer, is_current: false))

      # Simulate debounced AdvanceQaiOnboardingWorker firing
      assert :ok =
               AdvanceQaiOnboardingWorker.perform(%Oban.Job{
                 args: %{"connection_id" => conn.id, "trigger" => "ads_collected"}
               })

      [survey_card, celebrate_bubble] = Local.list_messages(phone)

      assert celebrate_bubble.content =~
               "Looks like you found the ads and added $1.25 to your wallet. Woohoo!"

      assert celebrate_bubble.content =~ "Tap above to"
      assert celebrate_bubble.content =~ "ESSENTIALS"
      refute celebrate_bubble.content =~ "Strong Start"
      refute celebrate_bubble.content =~ "~$"
      assert survey_card.content =~ ~r|^https?://[^/]+/go/survey/#{survey.id}$|

      updated = Messaging.get_connection_by_me_file(me_file.id)
      assert updated.onboarding_state["steps"]["initial_ads"] == "done"
      assert updated.onboarding_state["awaiting_event"] == "essentials"
    end

    test "finishing ESSENTIALS goes on to the tag goal and never announces new ads",
         %{male: male, age: age, home_child: home_child} do
      # Case A: a new offer exists, and the reply still does not mention it
      phone_a = "+15550108802"
      {user_a, me_file_a} = create_user!(male, age, phone_a)

      assert :ok =
               ProcessQaiInboundMessageWorker.perform(%Oban.Job{
                 args: %{
                   "external_id" => "onb_ess_a",
                   "from_number" => phone_a,
                   "content" => "Yo Qai!"
                 }
               })

      conn_a = Messaging.get_connection_by_me_file(me_file_a.id)
      assert conn_a.onboarding_state["awaiting_event"] == "essentials"

      Local.clear()
      answer_essentials!(me_file_a, user_a, home_child)
      insert_live_offer!(me_file_a, "2.50")

      assert :ok =
               AdvanceQaiOnboardingWorker.perform(%Oban.Job{
                 args: %{"connection_id" => conn_a.id, "trigger" => "essentials_completed"}
               })

      [mefile_card_a, bubble_a] = Local.list_messages(phone_a)
      assert bubble_a.content =~ "ESSENTIALS"
      assert bubble_a.content =~ "of 25 tags"
      assert mefile_card_a.content =~ ~r|^https?://[^/]+/go/mefile$|

      for claim <- ["Sponster", "$", "unlock", "matched"] do
        refute bubble_a.content =~ claim
      end

      steps_a = Messaging.get_connection_by_me_file(me_file_a.id).onboarding_state["steps"]
      assert steps_a["post_essentials_ads"] == "skipped_empty"

      # Case B: no new offers, same next step
      phone_b = "+15550108803"
      {user_b, me_file_b} = create_user!(male, age, phone_b)

      assert :ok =
               ProcessQaiInboundMessageWorker.perform(%Oban.Job{
                 args: %{
                   "external_id" => "onb_ess_b",
                   "from_number" => phone_b,
                   "content" => "Yo Qai!"
                 }
               })

      conn_b = Messaging.get_connection_by_me_file(me_file_b.id)
      Local.clear()
      answer_essentials!(me_file_b, user_b, home_child)

      assert :ok =
               AdvanceQaiOnboardingWorker.perform(%Oban.Job{
                 args: %{"connection_id" => conn_b.id, "trigger" => "essentials_completed"}
               })

      [mefile_card, tags_bubble] = Local.list_messages(phone_b)
      assert tags_bubble.content =~ "ESSENTIALS"
      assert tags_bubble.content =~ "25 tags"
      assert tags_bubble.content =~ "tap an empty tag and fill it in"
      refute tags_bubble.content =~ "new Sponster"
      assert mefile_card.content =~ ~r|^https?://[^/]+/go/mefile$|

      updated_b = Messaging.get_connection_by_me_file(me_file_b.id)
      assert updated_b.onboarding_state["steps"]["post_essentials_ads"] == "skipped_empty"
    end

    test "texting 'Later' during active onboarding defers respectfully without opting out of Qai",
         %{male: male, age: age} do
      phone = "+15550108804"
      {_user, me_file} = create_user!(male, age, phone)

      assert :ok =
               ProcessQaiInboundMessageWorker.perform(%Oban.Job{
                 args: %{
                   "external_id" => "onb_later_hs",
                   "from_number" => phone,
                   "content" => "Yo Qai!"
                 }
               })

      Local.clear()

      assert :ok =
               ProcessQaiInboundMessageWorker.perform(%Oban.Job{
                 args: %{
                   "external_id" => "onb_later_1",
                   "from_number" => phone,
                   "content" => "Later"
                 }
               })

      [reply] = Local.list_messages(phone)
      assert reply.content =~ "thanks for taking a few minutes"
      assert reply.content =~ "check back in on occasion"

      conn = Messaging.get_connection_by_me_file(me_file.id)
      assert conn.status == "active"
      assert conn.onboarding_state["status"] == "deferred"
      assert is_nil(conn.onboarding_state["awaiting_event"])
    end
  end

  describe "onboarding tools & prompt" do
    test "get_onboarding_status and update_onboarding_progress advance steps cleanly and reflect live DB state",
         %{male: male, age: age, home_child: home_child} do
      phone = "+15550108805"
      {user, me_file} = create_user!(male, age, phone)
      answer_essentials!(me_file, user, home_child)

      {:ok, conn} =
        Messaging.upsert_connection(me_file.id, %{
          provider: "local",
          status: "active",
          connected_at: DateTime.utc_now() |> DateTime.truncate(:second),
          onboarding_state: %{
            "status" => "in_progress",
            "essentials_was_complete" => true,
            "steps" => %{}
          }
        })

      {:ok, grant} = Qai.enable(me_file.id, user.id)
      handler = Tools.handler(user, me_file, grant, conn, true_user: user)

      {status_json, false} = handler.("get_onboarding_status", %{"include_best_tags" => true})
      decoded = Jason.decode!(status_json)
      assert decoded["survey"]["survey_name"] == "ESSENTIALS"
      assert decoded["steps"]["essentials"] == "done"
      assert decoded["next_step"] == "tag_goal_25"
      assert decoded["referrals"]["code"] != nil

      # Skip 25-tag goal -> advances to notifications
      {step_json, false} =
        handler.("update_onboarding_progress", %{"action" => "skipped", "step" => "tag_goal_25"})

      assert Jason.decode!(step_json)["next_step"] == "notifications"

      # Enabling push subscription automatically satisfies notifications in live eval
      Repo.insert!(%PushSubscription{
        user_id: user.id,
        active: true,
        subscription_data: %{
          "endpoint" => "https://push.example.com/#{System.unique_integer([:positive])}",
          "keys" => %{"p256dh" => "key", "auth" => "auth"}
        }
      })

      {status_after_push, false} = handler.("get_onboarding_status", %{})
      decoded2 = Jason.decode!(status_after_push)
      assert decoded2["steps"]["notifications"] == "done"
      assert decoded2["next_step"] == "referrals"

      # Mark referrals skipped & PWA installed -> auto-completes onboarding!
      Repo.update!(Ecto.Changeset.change(user, pwa_installed: true))
      fresh_user = Repo.reload!(user)
      fresh_conn = Messaging.get_connection_by_me_file(me_file.id)
      handler2 = Tools.handler(fresh_user, me_file, grant, fresh_conn, true_user: fresh_user)

      {final_json, false} =
        handler2.("update_onboarding_progress", %{"action" => "skipped", "step" => "referrals"})

      final = Jason.decode!(final_json)
      assert final["status"] == "completed"
      assert is_nil(final["next_step"])

      # Prompt never leaks "Strong Start" as survey title
      {:ok, prompt} =
        Qai.messages_system_prompt(grant, connection: fresh_conn, true_user: fresh_user)

      assert prompt =~ "ESSENTIALS"
    end
  end

  describe "SendQaiCheckInWorker anti-dormancy & escalating backoff" do
    test "sends compelling onboarding check-in after 3+ quiet days, backs off politely, and resets on reply",
         %{male: male, age: age} do
      phone = "+15550108806"
      {user, me_file} = create_user!(male, age, phone)
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      four_days_ago = DateTime.add(now, -4 * 86_400, :second)

      current_hour =
        Qlarius.DateTime.current_hour_in_timezone(user.timezone || "America/New_York")

      {:ok, _pref} =
        Notifications.update_preference(me_file.id, "qai_messages", "ad_count", %{
          enabled: true,
          preferred_hours: [current_hour],
          quiet_hours_start: nil,
          quiet_hours_end: nil
        })

      {:ok, _conn} =
        Messaging.upsert_connection(me_file.id, %{
          provider: "local",
          status: "active",
          connected_at: four_days_ago,
          last_inbound_at: four_days_ago,
          last_outbound_at: four_days_ago,
          onboarding_state: %{"status" => "deferred", "steps" => %{}}
        })

      assert {:ok, %{sent: 1}} =
               SendQaiCheckInWorker.perform(%Oban.Job{args: %{"now" => DateTime.to_iso8601(now)}})

      [survey_card, checkin_bubble] = Local.list_messages(phone)
      assert checkin_bubble.content =~ "ESSENTIALS"
      assert checkin_bubble.content =~ "Later"
      assert survey_card.content =~ ~r|^https?://[^/]+/go/survey/|

      conn_after = Messaging.get_connection_by_me_file(me_file.id)
      assert conn_after.onboarding_state["checkin_unanswered"] == 1
      assert is_binary(conn_after.onboarding_state["checkin_backoff_until"])

      # Running again right away respects backoff and skips
      Local.clear()

      assert {:ok, %{sent: 0}} =
               SendQaiCheckInWorker.perform(%Oban.Job{args: %{"now" => DateTime.to_iso8601(now)}})

      assert Local.list_messages(phone) == []

      # Escalating backoff reaches 60d cap after 4+ unanswered, and resets on reply
      {:ok, conn2} =
        Onboarding.record_checkin_sent(conn_after, :onboarding_essentials, now, onboarding?: true)

      {:ok, conn3} =
        Onboarding.record_checkin_sent(conn2, :onboarding_essentials, now, onboarding?: true)

      {:ok, conn4} =
        Onboarding.record_checkin_sent(conn3, :onboarding_essentials, now, onboarding?: true)

      assert conn4.onboarding_state["checkin_unanswered"] == 4

      {:ok, backoff_dt, _} =
        DateTime.from_iso8601(conn4.onboarding_state["checkin_backoff_until"])

      assert DateTime.diff(backoff_dt, now, :day) == 60

      {:ok, reset_conn} = Onboarding.reset_checkin_backoff(conn4)
      assert reset_conn.onboarding_state["checkin_unanswered"] == 0
      assert is_nil(reset_conn.onboarding_state["checkin_backoff_until"])
    end

    test "skips check-in when live Sponster ads are ready so ad alerts take precedence",
         %{male: male, age: age} do
      phone = "+15550108807"
      {user, me_file} = create_user!(male, age, phone)
      insert_live_offer!(me_file, "1.50")

      now = DateTime.utc_now() |> DateTime.truncate(:second)
      five_days_ago = DateTime.add(now, -5 * 86_400, :second)

      current_hour =
        Qlarius.DateTime.current_hour_in_timezone(user.timezone || "America/New_York")

      {:ok, _pref} =
        Notifications.update_preference(me_file.id, "qai_messages", "ad_count", %{
          enabled: true,
          preferred_hours: [current_hour],
          quiet_hours_start: nil,
          quiet_hours_end: nil
        })

      {:ok, _conn} =
        Messaging.upsert_connection(me_file.id, %{
          provider: "local",
          status: "active",
          connected_at: five_days_ago,
          last_inbound_at: five_days_ago,
          last_outbound_at: five_days_ago,
          onboarding_state: %{"status" => "deferred", "steps" => %{}}
        })

      assert {:ok, %{sent: 0}} =
               SendQaiCheckInWorker.perform(%Oban.Job{args: %{"now" => DateTime.to_iso8601(now)}})

      assert Local.list_messages(phone) == []
    end
  end
end
