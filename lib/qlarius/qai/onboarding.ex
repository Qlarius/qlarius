defmodule Qlarius.Qai.Onboarding do
  @moduledoc """
  Opinionated, respectful Qai Messages onboarding state machine and live
  milestone evaluator.

  Tracks 7 consumer onboarding objectives in order (skipping anything already
  completed in-app or declined by the user):
    1. `initial_ads` — Collect live Sponster ads ready at handshake
    2. `essentials` — Complete the designated onboarding survey (using its real
       `surveys.name`, e.g. `ESSENTIALS`)
    3. `post_essentials_ads` — Celebrate and collect newly matched ads ONLY when
       new offers appear after tags are added
    4. `tag_goal_25` — Optional push to 25 tags (Qai can pick the best remaining
       tags, while noting MeFile Builder in the app is often faster)
    5. `notifications` — Enable notifications / set Qai Messages alert hours
    6. `referrals` — Share personal referral link to earn when friends view ads
    7. `install_app` — Add Qadabra to Home Screen (PWA) for best experience
  """

  import Ecto.Query

  alias Qlarius.Accounts.SignupEvents
  alias Qlarius.Accounts.User
  alias Qlarius.Jobs.AdvanceQaiOnboardingWorker
  alias Qlarius.Notifications
  alias Qlarius.Notifications.PushSubscription
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Qai.TagIntegrity
  alias Qlarius.Qai.TagPriorities
  alias Qlarius.Qlink.Urls
  alias Qlarius.Referrals
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.CampaignFilters
  alias Qlarius.Sponster.{Offer, Offers}
  alias Qlarius.System, as: QSystem
  alias Qlarius.YouData.MeFiles.{MeFile, MeFileTag}
  alias Qlarius.YouData.Traits.Trait

  @ordered_steps ~w(initial_ads essentials post_essentials_ads tag_goal_25 notifications referrals install_app)

  @bailout_phrases MapSet.new([
                     "later",
                     "maybe later",
                     "not now",
                     "not right now",
                     "some other time",
                     "another time",
                     "later please",
                     "ill do it later",
                     "i ll do it later",
                     "do it later",
                     "bail",
                     "good for now",
                     "im good for now",
                     "i m good for now",
                     "all set for now"
                   ])

  @doc "Canonical ordered list of onboarding step keys."
  def ordered_steps, do: @ordered_steps

  @doc """
  Returns true when a short user reply is asking to defer onboarding for later.
  """
  def onboarding_bailout?(text) when is_binary(text) do
    if String.contains?(text, "?") do
      false
    else
      normalized =
        text
        |> String.trim()
        |> String.downcase()
        |> String.replace(~r/[^\w\s]/u, " ")
        |> String.replace(~r/\s+/, " ")
        |> String.trim()

      MapSet.member?(@bailout_phrases, normalized)
    end
  end

  def onboarding_bailout?(_), do: false

  @doc """
  Evaluates live onboarding progress from database state + persisted
  `connection.onboarding_state`.
  """
  def evaluate(%MeFile{} = me_file, opts \\ []) do
    connection =
      Keyword.get_lazy(opts, :connection, fn ->
        Messaging.get_connection_by_me_file(me_file.id)
      end)

    true_user = Keyword.get(opts, :true_user) || load_true_user(me_file)
    grant = Keyword.get(opts, :grant)
    state = onboarding_state(connection)
    stored_steps = Map.get(state, "steps", %{})

    live_ads = live_ads_snapshot(me_file)
    essentials = essentials_progress(me_file.id)
    tag_goal = QSystem.get_global_variable_int("STRONG_START_TAG_GOAL", 25)
    tag_count = answered_parent_trait_count(me_file.id)

    web_push_enabled? = web_push_enabled?(true_user)
    qai_pref = Notifications.get_preference(me_file.id, "qai_messages", "ad_count")

    referral_count =
      "mefile"
      |> Referrals.list_referrals_for_referrer(me_file.id)
      |> length()

    referral_code = ensure_referral_code(me_file)
    referral_link = if referral_code, do: Urls.public_app_url("/?ref=#{referral_code}"), else: nil

    pwa_installed? = match?(%User{pwa_installed: true}, true_user)

    known_offer_ids = Map.get(state, "known_offer_ids", [])

    new_offers_after_tags =
      if Map.get(state, "essentials_was_complete") == true or
           Map.get(stored_steps, "post_essentials_ads") == "skipped_empty" do
        []
      else
        Enum.filter(live_ads.offers, fn o -> o.id not in known_offer_ids end)
      end

    step_statuses = %{
      "initial_ads" => resolve_initial_ads_status(stored_steps, state, live_ads),
      "essentials" => resolve_essentials_status(stored_steps, essentials),
      "post_essentials_ads" =>
        resolve_post_essentials_ads_status(
          stored_steps,
          state,
          essentials,
          new_offers_after_tags
        ),
      "tag_goal_25" => resolve_tag_goal_status(stored_steps, tag_count, tag_goal),
      "notifications" => resolve_notifications_status(stored_steps, web_push_enabled?),
      "referrals" => resolve_referrals_status(stored_steps, referral_count),
      "install_app" => resolve_install_app_status(stored_steps, pwa_installed?)
    }

    status = Map.get(state, "status", "not_started")

    next_step =
      if status in ["completed", "deferred"] do
        nil
      else
        Enum.find(@ordered_steps, fn step -> Map.get(step_statuses, step) == "pending" end)
      end

    new_offers_total =
      new_offers_after_tags
      |> Enum.reduce(Decimal.new(0), fn o, acc ->
        Decimal.add(acc, o.offer_amt || Decimal.new(0))
      end)
      |> Decimal.round(2)
      |> Decimal.to_string()

    %{
      status: status,
      awaiting_event: Map.get(state, "awaiting_event"),
      next_step: next_step,
      steps: step_statuses,
      live_ads: live_ads,
      new_offers_after_tags: %{
        count: length(new_offers_after_tags),
        total_value: new_offers_total,
        offer_ids: Enum.map(new_offers_after_tags, & &1.id)
      },
      essentials: essentials,
      tags: %{
        count: tag_count,
        goal: tag_goal,
        remaining: max(tag_goal - tag_count, 0),
        mefile_url: public_url("/go/mefile")
      },
      notifications: %{
        web_push_enabled?: web_push_enabled?,
        qai_messages_enabled?: if(qai_pref, do: qai_pref.enabled, else: true),
        preferred_hours: (qai_pref && qai_pref.preferred_hours) || [9, 18],
        url: public_url("/go/notifications")
      },
      referrals: %{
        count: referral_count,
        code: referral_code,
        referral_link: referral_link,
        url: public_url("/go/referrals")
      },
      install_app: %{
        installed?: pwa_installed?,
        url: public_url("/go/home")
      },
      best_remaining_tags:
        if(tag_count < tag_goal and Keyword.get(opts, :include_best_tags, false),
          do: best_remaining_tags(me_file.id, grant: grant, limit: min(tag_goal - tag_count, 10)),
          else: []
        )
    }
  end

  @doc """
  Initializes `onboarding_state` during first handshake and returns the split
  welcome bubble (vCard intro) and kickoff bubble (immediate value + `/go/*` card).
  """
  def initialize_on_handshake(
        %Connection{} = connection,
        %MeFile{} = me_file,
        %User{} = true_user,
        %User{} = active_user,
        now \\ now()
      ) do
    live_ads = live_ads_snapshot(me_file)
    essentials = essentials_progress(me_file.id)
    tag_goal = QSystem.get_global_variable_int("STRONG_START_TAG_GOAL", 25)
    tag_count = answered_parent_trait_count(me_file.id)
    now_iso = DateTime.to_iso8601(now)

    initial_steps =
      %{}
      |> maybe_put_step("initial_ads", if(live_ads.ad_count == 0, do: "skipped_empty", else: nil))
      |> maybe_put_step("essentials", if(essentials.complete?, do: "done", else: nil))
      |> maybe_put_step(
        "post_essentials_ads",
        if(essentials.complete?, do: "skipped_empty", else: nil)
      )
      |> maybe_put_step("tag_goal_25", if(tag_count >= tag_goal, do: "done", else: nil))

    awaiting_event =
      cond do
        live_ads.ad_count > 0 -> "initial_ads"
        not essentials.complete? -> "essentials"
        true -> nil
      end

    state = %{
      "status" => "in_progress",
      "started_at" => now_iso,
      "handshake_ad_count" => live_ads.ad_count,
      "known_offer_ids" => live_ads.offer_ids,
      "essentials_was_complete" => essentials.complete?,
      "awaiting_event" => awaiting_event,
      "awaiting_since" => if(awaiting_event, do: now_iso, else: nil),
      "steps" => initial_steps,
      "checkin_unanswered" => 0,
      "checkin_backoff_until" => nil
    }

    {:ok, updated_conn} = Messaging.update_connection(connection, %{onboarding_state: state})

    welcome_text =
      "Yo #{active_user.alias}! I'm Qai — your Qadabra concierge. Save my contact card below first so my messages always feel personal and come through reliably."

    kickoff_text =
      build_kickoff_text(live_ads, essentials, tag_count, tag_goal, me_file, true_user)

    {:ok, updated_conn, %{welcome_text: welcome_text, kickoff_text: kickoff_text}}
  end

  defp build_kickoff_text(live_ads, essentials, tag_count, tag_goal, me_file, true_user) do
    cond do
      live_ads.ad_count > 0 ->
        plural = if live_ads.ad_count == 1, do: "ad", else: "ads"

        "If you have a couple minutes now, I'd love to start you off right — you already have #{live_ads.ad_count} Sponster #{plural} offering $#{live_ads.total_value} ready for your wallet. Let's start by collecting that money into your wallet! (Text 'Later' anytime if you'd rather pick this up another time.)\n#{live_ads.ads_url}"

      not essentials.complete? ->
        survey_line =
          if is_binary(essentials.survey_url), do: "\n#{essentials.survey_url}", else: ""

        "If you have a couple minutes now, I'd love to start you off right — completing your #{essentials.survey_name} tags (#{essentials.remaining} quick ones) unlocks Sponster ads that pay into your wallet. Want to knock them out here or tap above to zip through in the app? (Text 'Later' anytime if you'd rather pick this up another time.)#{survey_line}"

      tag_count < tag_goal ->
        "If you have a couple minutes now, I'd love to start you off right — you're at #{tag_count}/#{tag_goal} tags! Reaching #{tag_goal} unlocks even more relevant Sponster offers. I can pick the best remaining ones for you here, though the app is often easier — just tap an empty tag and fill it in. (Text 'Later' anytime.)\n#{public_url("/go/mefile")}"

      not web_push_enabled?(true_user) ->
        "If you have a minute now, turning on notifications ensures you catch fresh Sponster ads right when they drop — before campaigns fill up. You can also tell me your preferred hours right here so I only text when it fits your schedule. (Text 'Later' anytime.)\n#{public_url("/go/notifications")}"

      true ->
        referral_code = ensure_referral_code(me_file)

        code_note =
          if is_binary(referral_code),
            do: " Your referral code is #{referral_code}.",
            else: ""

        "Your MeFile is off to a great start! Next quick win: share your referral link with friends and you'll earn a bonus every time they collect Sponster ads — an easy way to grow your wallet passively.#{code_note} (Text 'Later' anytime.)\n#{public_url("/go/referrals")}"
    end
  end

  @doc """
  Respectfully defers onboarding when the user texts "Later" (or opts out of
  remaining onboarding steps), without opting them out of Qai or ad alerts.
  """
  def defer_onboarding(%Connection{} = connection, now \\ now()) do
    state =
      connection
      |> onboarding_state()
      |> Map.put("status", "deferred")
      |> Map.put("deferred_at", DateTime.to_iso8601(now))
      |> Map.put("awaiting_event", nil)

    {:ok, updated} = Messaging.update_connection(connection, %{onboarding_state: state})

    {:ok, updated, wrap_up_reply(:deferred)}
  end

  @doc """
  Marks onboarding complete and returns a warm wrap-up message.
  """
  def complete_onboarding(%Connection{} = connection, now \\ now()) do
    state =
      connection
      |> onboarding_state()
      |> Map.put("status", "completed")
      |> Map.put("completed_at", DateTime.to_iso8601(now))
      |> Map.put("awaiting_event", nil)

    {:ok, updated} = Messaging.update_connection(connection, %{onboarding_state: state})
    SignupEvents.milestone_completed("qai", "qai-#{updated.id}")

    {:ok, updated, wrap_up_reply(:completed)}
  end

  @doc """
  Updates a single onboarding step (`"done"` or `"skipped"`), advances
  `awaiting_event` if appropriate, and auto-completes when no pending steps remain.
  """
  def update_step(%Connection{} = connection, %MeFile{} = me_file, step, step_status, opts \\ [])
      when step in @ordered_steps and step_status in ["done", "skipped", "skipped_empty"] do
    now = Keyword.get(opts, :now, now())
    state = onboarding_state(connection)
    steps = Map.get(state, "steps", %{}) |> Map.put(step, step_status)

    state =
      state
      |> Map.put("steps", steps)
      |> maybe_clear_awaiting_for_step(step)
      |> maybe_capture_offer_snapshot_for_step(step, me_file)

    {:ok, updated} = Messaging.update_connection(connection, %{onboarding_state: state})

    if step_status == "done" do
      SignupEvents.milestone_completed("setup", "step-#{me_file.id}-#{step}")
    end

    eval = evaluate(me_file, connection: updated, true_user: Keyword.get(opts, :true_user))

    if is_nil(eval.next_step) and eval.status == "in_progress" do
      {:ok, completed_conn, _reply} = complete_onboarding(updated, now)

      {:ok, completed_conn,
       evaluate(me_file, connection: completed_conn, true_user: Keyword.get(opts, :true_user))}
    else
      {:ok, updated, eval}
    end
  end

  @doc """
  Clears anti-dormancy check-in backoff counters when the user texts back.
  """
  def reset_checkin_backoff(%Connection{} = connection) do
    state = onboarding_state(connection)

    if Map.get(state, "checkin_unanswered", 0) > 0 or
         not is_nil(Map.get(state, "checkin_backoff_until")) do
      updated_state =
        state
        |> Map.put("checkin_unanswered", 0)
        |> Map.put("checkin_backoff_until", nil)

      Messaging.update_connection(connection, %{onboarding_state: updated_state})
    else
      {:ok, connection}
    end
  end

  @doc """
  Records an outbound anti-dormancy check-in and computes escalating backoff:
  4d (onboarding) or 7d (general) -> 14d -> 30d -> 60d cap.
  """
  def record_checkin_sent(%Connection{} = connection, kind, now \\ now(), opts \\ []) do
    state = onboarding_state(connection)
    next_unanswered = (Map.get(state, "checkin_unanswered") || 0) + 1
    onboarding_kind? = Keyword.get(opts, :onboarding?, false)

    backoff_days =
      cond do
        next_unanswered == 1 and onboarding_kind? -> 4
        next_unanswered == 1 -> 7
        next_unanswered == 2 -> 14
        next_unanswered == 3 -> 30
        true -> 60
      end

    backoff_until = DateTime.add(now, backoff_days * 86_400, :second)

    updated_state =
      state
      |> Map.put("checkin_unanswered", next_unanswered)
      |> Map.put("checkin_backoff_until", DateTime.to_iso8601(backoff_until))
      |> Map.put("last_checkin_at", DateTime.to_iso8601(now))
      |> Map.put("last_checkin_kind", to_string(kind))

    Messaging.update_connection(connection, %{
      last_outbound_at: now,
      onboarding_state: updated_state
    })
  end

  @doc """
  Hook called after an `AdEvent` credits a MeFile's ledger.
  Zero overhead unless the MeFile has an active Qai Messages onboarding waiting
  on `initial_ads` or `post_essentials_ads`.
  """
  def maybe_schedule_ad_collected(me_file_id) when is_integer(me_file_id) do
    case active_onboarding_connection(me_file_id) do
      %Connection{onboarding_state: %{"awaiting_event" => event}} = conn
      when event in ["initial_ads", "post_essentials_ads"] ->
        remaining = live_ad_count(me_file_id)
        delay_seconds = if remaining == 0, do: 25, else: 150

        %{connection_id: conn.id, trigger: "ads_collected"}
        |> AdvanceQaiOnboardingWorker.new(
          schedule_in: delay_seconds,
          replace: [:scheduled_at]
        )
        |> Oban.insert()

        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  def maybe_schedule_ad_collected(_), do: :ok

  @doc """
  Hook called after offer reconciliation or tag updates.
  When an active onboarding connection is awaiting `essentials` and the survey
  is now complete, schedules `AdvanceQaiOnboardingWorker` with a 30s settle
  window so newly matched Sponster offers are visible before Qai texts back.
  """
  def maybe_schedule_essentials_check(me_file_id) when is_integer(me_file_id) do
    case active_onboarding_connection(me_file_id) do
      %Connection{onboarding_state: %{"awaiting_event" => "essentials"}} = conn ->
        if essentials_progress(me_file_id).complete? do
          %{connection_id: conn.id, trigger: "essentials_completed"}
          |> AdvanceQaiOnboardingWorker.new(
            schedule_in: 30,
            replace: [:scheduled_at]
          )
          |> Oban.insert()
        end

        :ok

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  def maybe_schedule_essentials_check(_), do: :ok

  @doc """
  Returns the best unanswered traits to help a user reach their 25-tag goal
  (prioritizing the onboarding survey and live-campaign demand).
  """
  def best_remaining_tags(me_file_id, opts \\ []) when is_integer(me_file_id) do
    limit = Keyword.get(opts, :limit, 10)
    grant = Keyword.get(opts, :grant)

    me_file_id
    |> TagPriorities.unanswered_priority_traits(
      grant: grant,
      limit: limit,
      url_style: :absolute
    )
    |> Map.fetch!(:traits)
    |> Enum.map(fn t ->
      %{id: t.id, name: t.name, live_campaigns: t.live_campaigns, builder_url: t.builder_url}
    end)
  end

  @doc """
  Builds the `ONBOARDING GUIDE` prompt block for `Qai.messages_system_prompt/2`.
  """
  def format_prompt_section(%MeFile{} = me_file, connection, opts \\ []) do
    eval = evaluate(me_file, Keyword.merge(opts, connection: connection, include_best_tags: true))
    survey_name = eval.essentials.survey_name

    case eval.status do
      "in_progress" ->
        next_step_guidance = format_next_step_guidance(eval)

        step_lines =
          @ordered_steps
          |> Enum.map_join("\n", fn step ->
            "- #{step}: #{Map.get(eval.steps, step)}"
          end)

        """
        ONBOARDING GUIDE (active — be politely opinionated and guide ONE objective at a time; never dump the whole checklist; NEVER say "Strong Start", always refer to the survey as "#{survey_name}"; NEVER put "~" before dollar amounts; always respect the user's pace and remind them they can text "Later" anytime if they want to bail):
        Status by step:
        #{step_lines}
        #{next_step_guidance}
        When the user finishes or skips a step, call `update_onboarding_progress` to keep progress synced and smoothly move to the next pending step. When they finish the final step or say "Later" / opt out of remaining steps, call `update_onboarding_progress(action: "complete" or "later")`, thank them warmly, and let them know you'll check back in on occasion to help them make the most of Qadabra.
        """
        |> String.trim()

      "deferred" ->
        "ONBOARDING STATUS: User deferred onboarding for later. Only bring up remaining onboarding steps if they ask what to do next or invite suggestions; never nag. Always refer to the core survey as \"#{survey_name}\" (never \"Strong Start\")."

      "completed" ->
        "ONBOARDING STATUS: Completed. Always refer to the core survey as \"#{survey_name}\" (never \"Strong Start\")."

      _ ->
        "ONBOARDING SURVEY NAME: Always refer to the core onboarding survey by its title \"#{survey_name}\" (never \"Strong Start\")."
    end
  end

  defp format_next_step_guidance(%{next_step: nil}),
    do: "CURRENT RECOMMENDED NEXT STEP: All steps done — thank them and wrap up warmly!"

  defp format_next_step_guidance(%{next_step: "initial_ads", live_ads: ads}) do
    "CURRENT RECOMMENDED NEXT STEP: initial_ads — #{ads.ad_count} live Sponster ads, $#{ads.total_value}, ready at #{ads.ads_url}. Encourage collecting that money into their wallet first."
  end

  defp format_next_step_guidance(%{next_step: "essentials", essentials: ess}) do
    url_note = if ess.survey_url, do: " (in-app link: #{ess.survey_url})", else: ""

    "CURRENT RECOMMENDED NEXT STEP: essentials — #{ess.remaining} of #{ess.total} #{ess.survey_name} tags remaining#{url_note}. Offer to knock them out one tag at a time here OR tap the link to finish quickly in the app."
  end

  defp format_next_step_guidance(%{
         next_step: "post_essentials_ads",
         new_offers_after_tags: new_ads,
         live_ads: ads
       }) do
    "CURRENT RECOMMENDED NEXT STEP: post_essentials_ads — #{new_ads.count} newly matched Sponster ads, $#{new_ads.total_value}, appeared right after their new tags! Celebrate how adding tags unlocked relevant ads and share #{ads.ads_url}."
  end

  defp format_next_step_guidance(%{
         next_step: "tag_goal_25",
         tags: tags,
         best_remaining_tags: best
       }) do
    picks =
      case best do
        [] -> ""
        list -> " Top picks to offer: #{Enum.map_join(Enum.take(list, 6), ", ", & &1.name)}."
      end

    "CURRENT RECOMMENDED NEXT STEP: tag_goal_25 (OPTIONAL) — User has #{tags.count}/#{tags.goal} tags (#{tags.remaining} to go). Offer to pick the best remaining tags for them if they have time, and offer to walk through them here while honestly suggesting the app might be easier (just tap an empty tag and fill it in: #{tags.mefile_url}).#{picks}"
  end

  defp format_next_step_guidance(%{next_step: "notifications", notifications: notif}) do
    "CURRENT RECOMMENDED NEXT STEP: notifications — Explain in 1–2 compelling sentences why notifications pay off (instant heads-up when high-value Sponster ads drop before campaigns fill up, plus they can tell you their preferred hours right here so you only text when it fits their schedule). Share #{notif.url}."
  end

  defp format_next_step_guidance(%{next_step: "referrals", referrals: ref}) do
    code_note =
      if is_binary(ref.referral_link),
        do: " Their personal referral link is #{ref.referral_link} (code: #{ref.code}).",
        else: ""

    "CURRENT RECOMMENDED NEXT STEP: referrals — Explain in 1–2 compelling sentences why referrals are worth sharing (earn a passive bonus every time friends they invite collect Sponster ads, with zero extra effort).#{code_note} Share #{ref.url}."
  end

  defp format_next_step_guidance(%{next_step: "install_app", install_app: app}) do
    "CURRENT RECOMMENDED NEXT STEP: install_app — Suggest adding Qadabra to their Home Screen for the best day-to-day experience (1-tap access to ads, wallet, and MeFile Builder). Share #{app.url}."
  end

  def wrap_up_reply(:deferred) do
    "No problem at all — thanks for taking a few minutes! I'll check back in on occasion with worthwhile offers and tips to help you make the most of Qadabra. Text me anytime, or reply PAUSE or STOP whenever you want."
  end

  def wrap_up_reply(:completed) do
    "Awesome — you're all set up and ready to make the most of Qadabra! Thanks for running through that with me. I'll check back in on occasion when there are worthwhile offers or quick ways to boost your earnings. Text me anytime!"
  end

  ## Live Data Helpers

  def live_ads_snapshot(%MeFile{} = me_file) do
    now_ndt = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    active_offers =
      from(o in Offer,
        join: c in assoc(o, :campaign),
        as: :campaign,
        where: o.me_file_id == ^me_file.id and o.is_current == true,
        order_by: [desc: o.offer_amt]
      )
      |> CampaignFilters.live_now(now_ndt)
      |> Repo.all()

    total_value = Offers.total_active_offer_amount(me_file) || Decimal.new(0)

    %{
      ad_count: length(active_offers),
      total_value: Decimal.to_string(Decimal.round(total_value, 2)),
      offer_ids: Enum.map(active_offers, & &1.id),
      offers: active_offers,
      ads_url: public_url("/go/ads")
    }
  end

  def live_ad_count(me_file_id) when is_integer(me_file_id) do
    now_ndt = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file_id and o.is_current == true,
      select: count(o.id)
    )
    |> CampaignFilters.live_now(now_ndt)
    |> Repo.one() || 0
  end

  def essentials_progress(me_file_id) when is_integer(me_file_id) do
    survey_id = TagPriorities.essentials_survey_id()
    survey_name = TagPriorities.essentials_survey_name(survey_id)

    case survey_id do
      id when is_integer(id) ->
        parent_ids = id |> TagPriorities.essentials_trait_order() |> Map.keys()

        total = length(parent_ids)

        answered =
          if total == 0 do
            0
          else
            from(mt in MeFileTag,
              join: t in Trait,
              on: t.id == mt.trait_id,
              where:
                mt.me_file_id == ^me_file_id and
                  (t.id in ^parent_ids or t.parent_trait_id in ^parent_ids),
              select: count(fragment("COALESCE(?, ?)", t.parent_trait_id, t.id), :distinct)
            )
            |> Repo.one() || 0
          end

        remaining = max(total - answered, 0)

        %{
          survey_id: id,
          survey_name: survey_name,
          answered: answered,
          total: total,
          remaining: remaining,
          complete?: total == 0 or remaining == 0,
          survey_url: TagIntegrity.survey_builder_url(id, :absolute)
        }

      _ ->
        %{
          survey_id: nil,
          survey_name: survey_name,
          answered: 0,
          total: 0,
          remaining: 0,
          complete?: true,
          survey_url: nil
        }
    end
  end

  def answered_parent_trait_count(me_file_id) when is_integer(me_file_id) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: t.id == mt.trait_id,
      join: parent in Trait,
      on: parent.id == coalesce(t.parent_trait_id, t.id),
      where: mt.me_file_id == ^me_file_id and parent.sensitivity_score < 2,
      select: count(parent.id, :distinct)
    )
    |> Repo.one() || 0
  end

  def web_push_enabled?(%User{id: user_id}) when is_integer(user_id) do
    from(s in PushSubscription, where: s.user_id == ^user_id and s.active == true)
    |> Repo.exists?()
  end

  def web_push_enabled?(_), do: false

  def ensure_referral_code(%MeFile{referral_code: code})
      when is_binary(code) and code != "",
      do: code

  def ensure_referral_code(%MeFile{} = me_file) do
    code = Referrals.generate_referral_code("mefile")

    case Referrals.set_referral_code(me_file, code) do
      {:ok, updated} -> updated.referral_code
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def onboarding_state(%Connection{onboarding_state: state}) when is_map(state), do: state
  def onboarding_state(_), do: %{}

  ## Internal Status Resolution

  defp resolve_initial_ads_status(stored_steps, state, live_ads) do
    case Map.get(stored_steps, "initial_ads") do
      status when status in ["done", "skipped", "skipped_empty"] ->
        status

      _ ->
        if Map.get(state, "handshake_ad_count", live_ads.ad_count) == 0,
          do: "skipped_empty",
          else: "pending"
    end
  end

  defp resolve_essentials_status(stored_steps, essentials) do
    cond do
      essentials.complete? ->
        "done"

      Map.get(stored_steps, "essentials") in ["done", "skipped"] ->
        Map.get(stored_steps, "essentials")

      true ->
        "pending"
    end
  end

  defp resolve_post_essentials_ads_status(stored_steps, state, essentials, new_offers_after_tags) do
    case Map.get(stored_steps, "post_essentials_ads") do
      status when status in ["done", "skipped", "skipped_empty"] ->
        status

      _ ->
        cond do
          Map.get(state, "essentials_was_complete") == true -> "skipped_empty"
          not essentials.complete? -> "waiting"
          new_offers_after_tags != [] -> "pending"
          true -> "skipped_empty"
        end
    end
  end

  defp resolve_tag_goal_status(stored_steps, tag_count, tag_goal) do
    cond do
      tag_count >= tag_goal ->
        "done"

      Map.get(stored_steps, "tag_goal_25") in ["done", "skipped"] ->
        Map.get(stored_steps, "tag_goal_25")

      true ->
        "pending"
    end
  end

  defp resolve_notifications_status(stored_steps, web_push_enabled?) do
    cond do
      web_push_enabled? ->
        "done"

      Map.get(stored_steps, "notifications") in ["done", "skipped"] ->
        Map.get(stored_steps, "notifications")

      true ->
        "pending"
    end
  end

  defp resolve_referrals_status(stored_steps, referral_count) do
    cond do
      referral_count > 0 ->
        "done"

      Map.get(stored_steps, "referrals") in ["done", "skipped"] ->
        Map.get(stored_steps, "referrals")

      true ->
        "pending"
    end
  end

  defp resolve_install_app_status(stored_steps, pwa_installed?) do
    cond do
      pwa_installed? ->
        "done"

      Map.get(stored_steps, "install_app") in ["done", "skipped"] ->
        Map.get(stored_steps, "install_app")

      true ->
        "pending"
    end
  end

  defp maybe_put_step(map, _key, nil), do: map
  defp maybe_put_step(map, key, val), do: Map.put(map, key, val)

  defp maybe_clear_awaiting_for_step(state, step) do
    if Map.get(state, "awaiting_event") == step do
      Map.put(state, "awaiting_event", nil)
    else
      state
    end
  end

  defp maybe_capture_offer_snapshot_for_step(state, "initial_ads", me_file) do
    live = live_ads_snapshot(me_file)
    Map.put(state, "known_offer_ids", live.offer_ids)
  end

  defp maybe_capture_offer_snapshot_for_step(state, _step, _me_file), do: state

  defp active_onboarding_connection(me_file_id) do
    from(c in Connection,
      where:
        c.me_file_id == ^me_file_id and
          c.status == "active" and
          fragment("?->>'status' = 'in_progress'", c.onboarding_state),
      limit: 1
    )
    |> Repo.one()
  end

  defp load_true_user(%MeFile{user_id: user_id}) when is_integer(user_id) do
    active_user = Repo.get(User, user_id)

    if active_user do
      from(u in User,
        join: pu in Qlarius.Accounts.UserProxy,
        on: pu.true_user_id == u.id,
        where: pu.proxy_user_id == ^active_user.id and pu.active == true,
        limit: 1
      )
      |> Repo.one() || active_user
    else
      nil
    end
  end

  defp load_true_user(_), do: nil

  defp public_url(path) do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}#{path}"
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
