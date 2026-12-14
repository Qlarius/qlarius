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
        new_ads = eval.new_offers_after_tags
        base_steps = Map.get(state, "steps", %{}) |> Map.put("essentials", "done")

        if new_ads.count > 0 do
          plural = if new_ads.count == 1, do: "ad", else: "ads"

          reply_text =
            "Nice work finishing #{survey_name}! Adding those tags already matched you with #{new_ads.count} new Sponster #{plural}, $#{new_ads.total_value}. (Text 'Later' anytime if you want to bail.)\n#{eval.live_ads.ads_url}"

          updated_state =
            state
            |> Map.put("steps", base_steps)
            |> Map.put("known_offer_ids", eval.live_ads.offer_ids)
            |> Map.put("awaiting_event", "post_essentials_ads")
            |> Map.put("awaiting_since", DateTime.to_iso8601(now))

          {:ok, updated_conn} =
            Messaging.update_connection(conn, %{onboarding_state: updated_state})

          send_onboarding_message(
            updated_conn,
            true_user,
            active_user,
            me_file,
            reply_text,
            "onboarding_auto_post_essentials_ads",
            now
          )
        else
          steps = Map.put(base_steps, "post_essentials_ads", "skipped_empty")

          updated_state =
            state
            |> Map.put("steps", steps)
            |> Map.put("known_offer_ids", eval.live_ads.offer_ids)
            |> Map.put("awaiting_event", nil)
            |> Map.put("awaiting_since", nil)

          {:ok, updated_conn} =
            Messaging.update_connection(conn, %{onboarding_state: updated_state})

          eval_after =
            Onboarding.evaluate(me_file, connection: updated_conn, true_user: true_user)

          reply_text =
            build_next_step_followup(
              "Nice work finishing #{survey_name}!",
              eval_after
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

    if not eval.essentials.complete? do
      survey_line =
        if is_binary(eval.essentials.survey_url), do: "\n#{eval.essentials.survey_url}", else: ""

      text =
        "#{intro} Next up, completing your #{eval.essentials.survey_name} tags (#{eval.essentials.remaining} quick ones) unlocks even more relevant Sponster offers. Want to knock them out here or tap above to zip through in the app? (Text 'Later' anytime if you want to bail.)#{survey_line}"

      {"essentials", DateTime.to_iso8601(now), text}
    else
      {nil, nil, build_next_step_followup(intro, eval)}
    end
  end

  defp build_post_ads_transition(
         "post_essentials_ads",
         collected_total,
         me_file,
         true_user,
         conn,
         steps,
         _now
       ) do
    temp_conn = %{conn | onboarding_state: Map.put(conn.onboarding_state || %{}, "steps", steps)}
    eval = Onboarding.evaluate(me_file, connection: temp_conn, true_user: true_user)

    intro =
      "Looks like you grabbed those new ads and added another $#{collected_total} to your wallet. Woohoo!"

    {nil, nil, build_next_step_followup(intro, eval)}
  end

  defp build_next_step_followup(intro, eval) do
    case eval.next_step do
      "tag_goal_25" ->
        "#{intro} If you've got a couple more minutes, getting to #{eval.tags.goal} tags (you're at #{eval.tags.count}) unlocks even better Sponster offers. I can pick the best remaining ones for you here, though the app is often easier — just tap an empty tag and fill it in. (Text 'Later' anytime if you want to bail.)\n#{eval.tags.mefile_url}"

      "notifications" ->
        "#{intro} Next quick win: turn on notifications so you get a heads-up the moment fresh Sponster ads drop — before campaigns fill up. You can also tell me your preferred hours right here so I only text when it fits your schedule. (Text 'Later' anytime.)\n#{eval.notifications.url}"

      "referrals" ->
        code_note =
          if is_binary(eval.referrals.code),
            do: " Your code is #{eval.referrals.code}.",
            else: ""

        "#{intro} Next quick win: share your referral link with friends and you'll earn a bonus every time they collect Sponster ads — an easy way to grow your wallet passively.#{code_note} (Text 'Later' anytime.)\n#{eval.referrals.url}"

      "install_app" ->
        "#{intro} Last quick tip: add Qadabra to your Home Screen for the best day-to-day experience and 1-tap access to ads and your wallet. (Text 'Later' anytime.)\n#{eval.install_app.url}"

      _ ->
        "#{intro} " <> Onboarding.wrap_up_reply(:completed)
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
