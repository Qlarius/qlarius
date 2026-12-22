defmodule Qlarius.Jobs.AdvanceQaiOnboardingWorker do
  @moduledoc """
  Debounced event-driven worker that automatically advances Qai Messages
  onboarding when the user completes an in-app milestone (so Qai does not have
  to wait for the user to text "done"):

    * `"ads_collected"` — Fired shortly after the user collects Sponster ads
      into their wallet during `initial_ads` or `post_essentials_ads`.
      Celebrates the exact `$X.XX` added to their wallet and prompts the next
      onboarding objective.
    * `"essentials_completed"` — Fired ~30s after the designated onboarding
      survey (e.g. `ESSENTIALS`) reaches 100% completion and offer sync settles.
      Checks whether newly matched ads appeared after the tags were added; only
      prompts about new ads if new offers are actually present, otherwise moves
      cleanly to the next objective.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [
      period: 600,
      keys: [:connection_id, :trigger],
      states: [:available, :scheduled]
    ]

  import Ecto.Query
  require Logger

  alias Qlarius.Accounts.User
  alias Qlarius.Onboarding.SetupPause
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Qai.{Onboarding, Sessions}
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.TagRecommendations.Pause

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"connection_id" => conn_id, "trigger" => trigger}
      })
      when trigger in ["ads_collected", "essentials_completed"] do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    with %Connection{} = conn <- Repo.get(Connection, conn_id),
         true <- Connection.active?(conn),
         true <- not SetupPause.connection_paused?(conn, now),
         %{"status" => "in_progress"} <- conn.onboarding_state || %{},
         {:ok, true_user, active_user, me_file} <- resolve_deliverable_persona(conn) do
      case trigger do
        "ads_collected" ->
          handle_ads_collected(conn, true_user, active_user, me_file, now)

        "essentials_completed" ->
          handle_essentials_completed(conn, true_user, active_user, me_file, now)
      end
    else
      _ -> :ok
    end
  end

  def perform(_job), do: :ok

  defp handle_ads_collected(conn, true_user, active_user, me_file, now) do
    state = conn.onboarding_state || %{}
    awaiting = Map.get(state, "awaiting_event")

    if awaiting not in ["initial_ads", "post_essentials_ads"] do
      :ok
    else
      since_ndt = awaiting_since_naive(state, conn)
      {collected_count, collected_total} = recent_collected_ad_stats(me_file.id, since_ndt)

      if collected_count == 0 do
        :ok
      else
        eval_before = Onboarding.evaluate(me_file, connection: conn, true_user: true_user)
        current_offer_ids = eval_before.live_ads.offer_ids

        steps =
          state
          |> Map.get("steps", %{})
          |> Map.put(awaiting, "done")

        {next_awaiting, next_awaiting_since, reply_text} =
          build_post_ads_transition(
            awaiting,
            collected_total,
            me_file,
            true_user,
            conn,
            steps,
            now
          )

        updated_state =
          state
          |> Map.put("steps", steps)
          |> Map.put("known_offer_ids", current_offer_ids)
          |> Map.put("awaiting_event", next_awaiting)
          |> Map.put("awaiting_since", next_awaiting_since)

        {:ok, updated_conn} =
          Messaging.update_connection(conn, %{onboarding_state: updated_state})

        send_onboarding_message(
          updated_conn,
          true_user,
          active_user,
          me_file,
          reply_text,
          "onboarding_auto_#{awaiting}",
          now
        )
      end
    end
  end

  defp handle_essentials_completed(conn, true_user, active_user, me_file, now) do
    state = conn.onboarding_state || %{}

    if Map.get(state, "awaiting_event") != "essentials" do
      :ok
    else
      eval = Onboarding.evaluate(me_file, connection: conn, true_user: true_user)

      if not eval.essentials.complete? do
        :ok
      else
        survey_name = eval.essentials.survey_name

        # New ads are never announced here: right after tagging, the news would
        # read as payment for particular answers. The usual alerts cover them.
        steps =
          state
          |> Map.get("steps", %{})
          |> Map.merge(%{"essentials" => "done", "post_essentials_ads" => "skipped_empty"})

        updated_state =
          state
          |> Map.put("steps", steps)
          |> Map.put("known_offer_ids", eval.live_ads.offer_ids)
          |> Map.put("awaiting_event", nil)
          |> Map.put("awaiting_since", nil)

        {:ok, updated_conn} =
          Messaging.update_connection(conn, %{onboarding_state: updated_state})

        eval_after = Onboarding.evaluate(me_file, connection: updated_conn, true_user: true_user)

        reply_text =
          build_next_step_followup(
            "Nice! Your #{survey_name} tags are saved to your MeFile.",
            eval_after,
            Pause.active?(me_file.id, now)
          )

        send_onboarding_message(
          updated_conn,
          true_user,
          active_user,
          me_file,
          reply_text,
          "onboarding_auto_essentials_done",
          now
        )
      end
    end
  end

  defp build_post_ads_transition(
         "initial_ads",
         collected_total,
         me_file,
         true_user,
         conn,
         steps,
         now
       ) do
    temp_conn = %{conn | onboarding_state: Map.put(conn.onboarding_state || %{}, "steps", steps)}
    eval = Onboarding.evaluate(me_file, connection: temp_conn, true_user: true_user)

    intro =
      "Looks like you found the ads and added $#{collected_total} to your wallet. Woohoo!"

    paused? = Pause.active?(me_file.id, now)

    if not eval.essentials.complete? and not paused? do
      survey_line =
        if is_binary(eval.essentials.survey_url), do: "\n#{eval.essentials.survey_url}", else: ""

      text =
        "#{intro}\n\nNext up: your #{eval.essentials.survey_name} tags (#{eval.essentials.remaining} quick ones). Want to do them here, or in the app?\n\nText 'Later' anytime.#{survey_line}"

      {"essentials", DateTime.to_iso8601(now), text}
    else
      {nil, nil, build_next_step_followup(intro, eval, paused?)}
    end
  end

  defp build_post_ads_transition(
         "post_essentials_ads",
         collected_total,
         me_file,
         true_user,
         conn,
         steps,
         now
       ) do
    temp_conn = %{conn | onboarding_state: Map.put(conn.onboarding_state || %{}, "steps", steps)}
    eval = Onboarding.evaluate(me_file, connection: temp_conn, true_user: true_user)

    intro =
      "Looks like you added another $#{collected_total} to your wallet. Woohoo!"

    {nil, nil, build_next_step_followup(intro, eval, Pause.active?(me_file.id, now))}
  end

  # Paused tagging still leaves the confirmation, without a next question.
  defp build_next_step_followup(intro, _eval, true), do: intro

  defp build_next_step_followup(intro, eval, false) do
    case eval.next_step do
      "tag_goal_25" ->
        "#{intro}\n\nWant to keep building your MeFile? You're at #{eval.tags.count} of #{eval.tags.goal} tags. I can suggest one here, or in the app just tap an empty tag and fill it in.\n\nText 'Later' anytime.\n#{eval.tags.mefile_url}"

      "notifications" ->
        "#{intro}\n\nNext quick win: turn on notifications for a heads-up when fresh Sponster ads drop. You can also tell me your preferred hours, so I only text when it suits you.\n\nText 'Later' anytime.\n#{eval.notifications.url}"

      "referrals" ->
        code_note =
          if is_binary(eval.referrals.code),
            do: " Your code is #{eval.referrals.code}.",
            else: ""

        "#{intro}\n\nNext quick win: share your referral link with friends and earn a bonus every time they collect Sponster ads.#{code_note}\n\nText 'Later' anytime.\n#{eval.referrals.url}"

      "install_app" ->
        "#{intro}\n\nLast quick tip: add Qadabra to your Home Screen for 1-tap access to your ads and wallet.\n\nText 'Later' anytime.\n#{eval.install_app.url}"

      _ ->
        "#{intro}\n\n" <> Onboarding.wrap_up_reply(:completed)
    end
  end

  defp send_onboarding_message(conn, true_user, active_user, me_file, clean_body, kind, now) do
    outbound_messages =
      Messaging.prepare_outbound_messages(clean_body, true_user, active_user)

    case Messaging.send_outbound_messages(true_user.mobile_number_encrypted, outbound_messages) do
      {:ok, meta} ->
        {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

        {:ok, msg} =
          Sessions.add_message(session, "assistant", clean_body,
            external_id: meta[:external_id],
            delivery_status: meta[:status],
            metadata: %{"kind" => kind}
          )

        {:ok, _} = Messaging.update_connection(conn, %{last_outbound_at: now})
        Messaging.broadcast_session_updated(session.id, msg)
        :ok

      {:error, reason} ->
        Logger.warning(
          "[AdvanceQaiOnboarding] Failed to send #{kind} for me_file=#{me_file.id}: #{inspect(reason)}"
        )

        :ok
    end
  end

  defp recent_collected_ad_stats(me_file_id, since_ndt) do
    row =
      from(ae in AdEvent,
        where: ae.me_file_id == ^me_file_id and ae.created_at >= ^since_ndt,
        select: {count(ae.id), coalesce(sum(ae.event_me_file_collect_amt), 0)}
      )
      |> Repo.one()

    case row do
      {count, sum} when is_integer(count) and count > 0 ->
        total =
          sum
          |> Decimal.new()
          |> Decimal.round(2)
          |> Decimal.to_string()

        {count, total}

      _ ->
        {0, "0.00"}
    end
  end

  defp awaiting_since_naive(state, conn) do
    iso = Map.get(state, "awaiting_since") || Map.get(state, "started_at")

    case iso do
      str when is_binary(str) ->
        case DateTime.from_iso8601(str) do
          {:ok, dt, _} -> DateTime.to_naive(dt) |> NaiveDateTime.truncate(:second)
          _ -> fallback_naive(conn)
        end

      _ ->
        fallback_naive(conn)
    end
  end

  defp fallback_naive(%Connection{connected_at: %DateTime{} = dt}) do
    DateTime.to_naive(dt) |> NaiveDateTime.truncate(:second)
  end

  defp fallback_naive(_conn) do
    NaiveDateTime.utc_now()
    |> NaiveDateTime.add(-3600, :second)
    |> NaiveDateTime.truncate(:second)
  end

  defp resolve_deliverable_persona(%Connection{me_file_id: me_file_id}) do
    case Repo.get(MeFile, me_file_id) |> Repo.preload(:user) do
      %MeFile{user: %User{} = active_user} = me_file ->
        true_user = resolve_true_user(active_user)
        current_persona = User.active_proxy_user_or_self(true_user)

        if current_persona.id == active_user.id and
             is_binary(true_user.mobile_number_encrypted) and
             true_user.mobile_number_encrypted != "" do
          {:ok, true_user, active_user, me_file}
        else
          :not_deliverable
        end

      _ ->
        :not_deliverable
    end
  end

  defp resolve_true_user(%User{} = active_user) do
    from(u in User,
      join: pu in Qlarius.Accounts.UserProxy,
      on: pu.true_user_id == u.id,
      where: pu.proxy_user_id == ^active_user.id and pu.active == true,
      limit: 1
    )
    |> Repo.one() || active_user
  end
end
