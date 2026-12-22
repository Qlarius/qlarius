defmodule Qlarius.Jobs.ProcessQaiInboundMessageWorker do
  @moduledoc """
  Processes an inbound text message sent to Qai on the dedicated `:qai_inbound`
  queue (bounded concurrency and 2-minute worker timeout):

    1. Loads inbound payload from a retention-controlled `qai_messages` row
       (`message_id`) — keeping plaintext message bodies and phone numbers out
       of `oban_jobs.args` (with safe fallback for encrypted unregistered-sender
       tokens and legacy in-flight job args).
    2. Crash-safe retry: if an inbound message was already persisted on attempt
       1 before a crash and no assistant reply went out yet, retries finish the
       turn and deliver the reply without duplicating the inbound row.
    3. Handles zero-LLM instant commands (STOP, START, PAUSE, FORGET) with
       context-aware handling for ambiguous words (`cancel`, `quit`, `end`) so
       declining a pending tag proposal does not opt the user out of all texts.
    4. Respects revoked Qai grants — never auto-recreates a grant the user
       revoked in the app.
    5. Runs ongoing 2-way Qai concierge turns via `Qai.Router.complete_conversation/2`
       with a wall-clock deadline, persistent DB rate limits, and PII-free
       timing logs (`prompt_ms`, `ai_ms`, `total_ms`).
  """

  use Oban.Worker,
    queue: :qai_inbound,
    max_attempts: 3

  require Logger

  alias Qlarius.Accounts.User
  alias Qlarius.Auth
  alias Qlarius.Notifications
  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.{Connection, Tools}
  alias Qlarius.Qai.{Message, Onboarding, RateLimiter, Router, Sessions, TagPolicy}
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile

  @hard_stop_words MapSet.new(~w(stop stopall unsubscribe optout))
  @soft_stop_words MapSet.new(~w(cancel quit end))
  @start_words MapSet.new(~w(start resume unstop))
  @pause_words MapSet.new(~w(pause quiet mute))
  @forget_words MapSet.new(~w(forget clear reset))
  @signin_words MapSet.new(~w(signin login))

  @phone_token_salt "qai-inbound-phone-v1"
  @phone_token_max_age 86_400
  @ai_wall_clock_timeout_ms 85_000

  @impl Oban.Worker
  def timeout(_job), do: :timer.seconds(120)

  @doc """
  Encrypts a phone number for transient unregistered-sender Oban args so raw
  phone numbers are never stored in `oban_jobs`.
  """
  def encrypt_phone(phone) when is_binary(phone) do
    Phoenix.Token.encrypt(QlariusWeb.Endpoint, @phone_token_salt, phone)
  end

  def decrypt_phone(token) when is_binary(token) do
    case Phoenix.Token.decrypt(QlariusWeb.Endpoint, @phone_token_salt, token,
           max_age: @phone_token_max_age
         ) do
      {:ok, phone} when is_binary(phone) -> {:ok, phone}
      _ -> :error
    end
  end

  def decrypt_phone(_), do: :error

  @doc """
  Builds an Oban job changeset, enabling uniqueness on `:external_id` only when
  a non-blank external_id is present so payloads missing a provider handle do
  not collide and drop subsequent distinct messages.
  """
  def build_job(args, opts \\ []) when is_map(args) do
    ext_id = args["external_id"] || args[:external_id]

    opts =
      if is_binary(ext_id) and ext_id != "" do
        Keyword.put_new(opts, :unique, period: 300, keys: [:external_id])
      else
        opts
      end

    new(args, opts)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"message_id" => msg_id} = args}) when is_integer(msg_id) do
    provider = args["provider"] || Messaging.adapter().provider_name()

    case Sessions.get_message_with_session(msg_id) do
      nil ->
        # Message was already deleted (e.g. via FORGET or retention sweep).
        :ok

      %Message{session: session} = user_msg ->
        if already_handled_message?(session.id, user_msg) do
          :ok
        else
          case resolve_target_for_session(session) do
            {:ok, target, from_number} ->
              handle_registered_sender(
                target,
                from_number,
                String.trim(user_msg.content || ""),
                user_msg.external_id,
                provider,
                user_msg
              )

            :not_found ->
              :ok
          end
        end
    end
  end

  def perform(%Oban.Job{args: %{"unregistered" => true, "encrypted_from" => token}}) do
    case decrypt_phone(token) do
      {:ok, from_number} ->
        case Messaging.resolve_active_target_for_phone(from_number) do
          :not_found -> handle_unregistered_sender(from_number)
          {:ok, _target} -> :ok
        end

      :error ->
        :ok
    end
  end

  # Legacy args fallback (supports tests and any jobs enqueued before deploy).
  def perform(%Oban.Job{args: args}) do
    from_number = Auth.normalize_phone(args["from_number"] || "")
    content = String.trim(args["content"] || "")
    external_id = normalize_external_id(args["external_id"])
    provider = args["provider"] || Messaging.adapter().provider_name()

    existing_msg = if external_id, do: Sessions.get_message_by_external_id(external_id), else: nil

    if existing_msg && already_handled_message?(existing_msg.qai_session_id, existing_msg) do
      :ok
    else
      case Messaging.resolve_active_target_for_phone(from_number) do
        :not_found ->
          handle_unregistered_sender(from_number)

        {:ok, target} ->
          handle_registered_sender(
            target,
            from_number,
            content,
            external_id,
            provider,
            existing_msg
          )
      end
    end
  end

  defp already_handled_message?(session_id, %Message{} = user_msg) do
    meta = user_msg.metadata || %{}

    meta["handled"] == true or
      meta["kind"] == "command" or
      Sessions.has_assistant_reply_after?(session_id, user_msg.id)
  end

  defp resolve_target_for_session(%{me_file_id: me_file_id}) do
    case Repo.get(MeFile, me_file_id) |> Repo.preload(:user) do
      %MeFile{user: %User{} = active_user} = me_file ->
        true_user = resolve_true_user(active_user)
        raw_phone = true_user.mobile_number_encrypted || active_user.mobile_number_encrypted

        if is_binary(raw_phone) and raw_phone != "" do
          {:ok, %{true_user: true_user, active_user: active_user, me_file: me_file},
           Auth.normalize_phone(raw_phone)}
        else
          :not_found
        end

      _ ->
        :not_found
    end
  end

  defp resolve_true_user(%User{} = active_user) do
    import Ecto.Query

    from(u in User,
      join: pu in Qlarius.Accounts.UserProxy,
      on: pu.true_user_id == u.id,
      where: pu.proxy_user_id == ^active_user.id and pu.active == true,
      limit: 1
    )
    |> Repo.one() || active_user
  end

  defp handle_unregistered_sender(from_number) do
    phone_hash = :crypto.hash(:sha256, from_number) |> Base.encode16(case: :lower)

    case RateLimiter.check_bucket("qai:unregistered:#{phone_hash}", 86_400, 3) do
      :ok ->
        connect_url = public_url("/go/connect")

        invite_text =
          "Yo! I'm Qai, the Qadabra concierge. Sign in or create your Qadabra account in under 2 minutes to get started here, then text me right back:\n#{connect_url}"

        outbound_messages = Messaging.prepare_outbound_messages(invite_text, nil, nil)
        _ = Messaging.send_outbound_messages(from_number, outbound_messages)

        :ok

      {:deny, _} ->
        :ok
    end
  end

  defp handle_registered_sender(
         %{true_user: true_user, active_user: active_user, me_file: me_file} = target,
         from_number,
         content,
         external_id,
         provider,
         existing_msg
       ) do
    normalized_cmd = normalize_command(content)
    connection = Messaging.get_connection_by_me_file(me_file.id)

    cond do
      MapSet.member?(@hard_stop_words, normalized_cmd) ->
        handle_stop(
          target,
          from_number,
          content,
          external_id,
          normalized_cmd,
          connection,
          existing_msg
        )

      MapSet.member?(@soft_stop_words, normalized_cmd) ->
        handle_soft_stop(
          target,
          from_number,
          content,
          external_id,
          normalized_cmd,
          connection,
          existing_msg
        )

      MapSet.member?(@start_words, normalized_cmd) ->
        handle_start(
          target,
          from_number,
          content,
          external_id,
          normalized_cmd,
          connection,
          provider,
          existing_msg
        )

      MapSet.member?(@pause_words, normalized_cmd) ->
        handle_pause(
          target,
          from_number,
          content,
          external_id,
          normalized_cmd,
          connection,
          existing_msg
        )

      MapSet.member?(@forget_words, normalized_cmd) ->
        handle_forget(
          target,
          from_number,
          content,
          external_id,
          normalized_cmd,
          connection,
          existing_msg
        )

      MapSet.member?(@signin_words, normalized_cmd) and
          (is_nil(connection) or connection.status != "opted_out") ->
        handle_signin(
          target,
          from_number,
          content,
          external_id,
          normalized_cmd,
          connection,
          existing_msg
        )

      is_nil(connection) or is_nil(connection.connected_at) ->
        handle_first_handshake(
          true_user,
          active_user,
          me_file,
          from_number,
          content,
          external_id,
          provider,
          existing_msg
        )

      connection.status == "opted_out" ->
        if normalized_cmd == "yoqai" do
          handle_first_handshake(
            true_user,
            active_user,
            me_file,
            from_number,
            content,
            external_id,
            provider,
            existing_msg
          )
        else
          mark_message_handled(existing_msg, %{"kind" => "opted_out_ignored"})
          :ok
        end

      true ->
        handle_conversation_turn(
          true_user,
          active_user,
          me_file,
          from_number,
          content,
          external_id,
          connection,
          existing_msg
        )
    end
  end

  defp handle_stop(
         %{true_user: true_user, active_user: active_user, me_file: me_file},
         from_number,
         content,
         external_id,
         normalized_cmd,
         connection,
         existing_msg
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case ensure_inbound_message(session, content, external_id, existing_msg, %{
           "kind" => "command",
           "command" => normalized_cmd,
           "handled" => true
         }) do
      :duplicate ->
        :ok

      {:ok, _} ->
        if connection do
          {:ok, _} = Messaging.opt_out_connection(connection)
        end

        _ =
          Notifications.update_preference(me_file.id, "qai_messages", "ad_count", %{
            enabled: false
          })

        body =
          "Got it — you're opted out of Qai texts. I won't message you again unless you text START."
          |> Messaging.maybe_prefix_proxy(true_user, active_user)

        _ = Messaging.send_message(from_number, body)
        Messaging.broadcast_session_updated(session.id)
        :ok
    end
  end

  # Ambiguous words ("cancel", "quit", "end") should NEVER silently opt out a
  # user who was cancelling a pending tag proposal. Dismiss any pending proposal
  # or ask a short clarifying question pointing them to STOP / PAUSE.
  defp handle_soft_stop(
         %{true_user: true_user, active_user: active_user, me_file: me_file},
         from_number,
         content,
         external_id,
         normalized_cmd,
         connection,
         existing_msg
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case ensure_inbound_message(session, content, external_id, existing_msg, %{
           "kind" => "command",
           "command" => normalized_cmd,
           "handled" => true
         }) do
      :duplicate ->
        :ok

      {:ok, _} ->
        had_pending? = connection != nil and not is_nil(connection.pending_tag_proposal)

        reply =
          if had_pending? do
            {:ok, _} = Tools.dismiss_pending_tag_proposal(me_file, connection)

            "No problem — cancelled that tag proposal. If you ever want to stop all Qai texts, reply STOP."
          else
            "Just to be sure — reply STOP if you want to opt out of all Qai texts, or PAUSE to only mute proactive alerts."
          end

        if connection do
          deliver_assistant_reply(
            true_user,
            active_user,
            connection,
            session,
            from_number,
            reply,
            metadata: %{"kind" => "soft_stop_clarification"}
          )
        else
          _ =
            Messaging.send_message(
              from_number,
              Messaging.maybe_prefix_proxy(reply, true_user, active_user)
            )

          Messaging.broadcast_session_updated(session.id)
          :ok
        end
    end
  end

  defp handle_start(
         %{true_user: true_user, active_user: active_user, me_file: me_file},
         from_number,
         content,
         external_id,
         normalized_cmd,
         connection,
         provider,
         existing_msg
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case ensure_inbound_message(session, content, external_id, existing_msg, %{
           "kind" => "command",
           "command" => normalized_cmd,
           "handled" => true
         }) do
      :duplicate ->
        :ok

      {:ok, _} ->
        now = now()

        {:ok, _conn} =
          case connection do
            %Connection{} = existing ->
              Messaging.resume_connection(existing)

            nil ->
              Messaging.upsert_connection(me_file.id, %{
                provider: provider,
                status: "active",
                connected_at: now,
                last_inbound_at: now
              })
          end

        enable_qai_preferences(me_file.id)

        body =
          "Welcome back, #{active_user.alias}! Qai texts are back on. Text PAUSE or STOP anytime."
          |> Messaging.maybe_prefix_proxy(true_user, active_user)

        _ = Messaging.send_message(from_number, body)
        Messaging.broadcast_session_updated(session.id)
        :ok
    end
  end

  defp handle_pause(
         %{true_user: true_user, active_user: active_user, me_file: me_file},
         from_number,
         content,
         external_id,
         normalized_cmd,
         connection,
         existing_msg
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case ensure_inbound_message(session, content, external_id, existing_msg, %{
           "kind" => "command",
           "command" => normalized_cmd,
           "handled" => true
         }) do
      :duplicate ->
        :ok

      {:ok, _} ->
        if connection do
          {:ok, _} = Messaging.pause_connection(connection)
        end

        _ =
          Notifications.update_preference(me_file.id, "qai_messages", "ad_count", %{
            enabled: false
          })

        body =
          "All quiet — I've paused proactive alerts. You can still text me anytime, or say START to turn alerts back on."
          |> Messaging.maybe_prefix_proxy(true_user, active_user)

        _ = Messaging.send_message(from_number, body)
        Messaging.broadcast_session_updated(session.id)
        :ok
    end
  end

  defp handle_forget(
         %{true_user: true_user, active_user: active_user, me_file: me_file},
         from_number,
         content,
         external_id,
         normalized_cmd,
         connection,
         existing_msg
       ) do
    with :ok <- claim_forget_window(external_id),
         {:ok, session} <- Sessions.get_or_create_messages_session(me_file.id),
         {:ok, _} <-
           ensure_inbound_message(session, content, external_id, existing_msg, %{
             "kind" => "command",
             "command" => normalized_cmd,
             "handled" => true
           }) do
      _ = Sessions.clear_messages_session(me_file.id)

      if connection do
        {:ok, _} = Messaging.update_connection(connection, %{pending_tag_proposal: nil})
      end

      body =
        "Done — I cleared our server-side conversation history. Fresh slate whenever you need me."
        |> Messaging.maybe_prefix_proxy(true_user, active_user)

      _ = Messaging.send_message(from_number, body)
      Messaging.broadcast_session_updated(session.id)
      :ok
    else
      :duplicate ->
        :ok
    end
  end

  defp claim_forget_window(nil), do: :ok

  defp claim_forget_window(external_id) do
    case RateLimiter.check_bucket("qai:forget:#{external_id}", 300, 1) do
      :ok -> :ok
      {:deny, _} -> :duplicate
    end
  end

  defp handle_signin(
         %{true_user: true_user, active_user: active_user, me_file: me_file},
         from_number,
         content,
         external_id,
         normalized_cmd,
         connection,
         existing_msg
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case ensure_inbound_message(session, content, external_id, existing_msg, %{
           "kind" => "command",
           "command" => normalized_cmd,
           "handled" => true
         }) do
      :duplicate ->
        :ok

      {:ok, _} ->
        reply =
          case Tools.generate_sign_in_link(true_user, "home") do
            {:ok, signin_url, _return_to} ->
              "Here's your one-time Qadabra sign-in link (good for 10 minutes — keeps you signed in on this device):\n#{signin_url}"

            {:error, :rate_limited} ->
              "You've requested several sign-in links this hour — try again in a bit, or sign in directly:\n#{public_url("/connect")}"
          end

        if connection do
          deliver_assistant_reply(
            true_user,
            active_user,
            connection,
            session,
            from_number,
            reply,
            metadata: %{"kind" => "signin_link"}
          )
        else
          outbound_messages =
            Messaging.prepare_outbound_messages(reply, true_user, active_user)

          _ = Messaging.send_outbound_messages(from_number, outbound_messages)
          Messaging.broadcast_session_updated(session.id)
          :ok
        end
    end
  end

  defp handle_first_handshake(
         true_user,
         active_user,
         me_file,
         from_number,
         content,
         external_id,
         provider,
         existing_msg
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case ensure_inbound_message(session, content, external_id, existing_msg, %{
           "kind" => "handshake"
         }) do
      :duplicate ->
        :ok

      {:ok, _user_msg} ->
        now = now()

        {:ok, connection} =
          Messaging.upsert_connection(me_file.id, %{
            provider: provider,
            status: "active",
            connected_at: now,
            last_inbound_at: now,
            consecutive_unanswered_alerts: 0,
            backoff_until: nil,
            paused_until: nil
          })

        # Enable Qai on first-ever handshake ONLY; never silently recreate a
        # grant the user explicitly revoked in the app.
        if Qai.grant_status(true_user.id, me_file.id) == :none do
          _ = Qai.enable(me_file.id, true_user.id)
        end

        enable_qai_preferences(me_file.id)

        {:ok, connection, %{welcome_text: welcome_text, kickoff_text: kickoff_text}} =
          Onboarding.initialize_on_handshake(connection, me_file, true_user, active_user, now)

        # Bubble 1: Intro + contact card suggestion (keeps the .vcf immediately beneath it).
        welcome_bubbles =
          Messaging.prepare_outbound_messages(welcome_text, true_user, active_user)

        welcome_meta =
          case Messaging.send_outbound_messages(from_number, welcome_bubbles) do
            {:ok, meta} -> meta
            {:error, _} -> %{external_id: nil, status: "error"}
          end

        {:ok, _} =
          Sessions.add_message(session, "assistant", welcome_text,
            external_id: welcome_meta[:external_id],
            delivery_status: welcome_meta[:status],
            metadata: %{"kind" => "handshake_welcome"}
          )

        vcard_sent_at =
          case Messaging.send_contact_card(from_number) do
            {:ok, _} -> now()
            {:error, _} -> nil
          end

        delay_ms = Messaging.handshake_bubble_delay_ms()
        if is_integer(delay_ms) and delay_ms > 0, do: Process.sleep(delay_ms)

        # Bubble 2 (+ standalone /go/* card): Opinionated value kickoff.
        kickoff_bubbles =
          Messaging.prepare_outbound_messages(kickoff_text, true_user, active_user)

        kickoff_meta =
          case Messaging.send_outbound_messages(from_number, kickoff_bubbles) do
            {:ok, meta} -> meta
            {:error, _} -> %{external_id: nil, status: "error"}
          end

        {:ok, _} =
          Sessions.add_message(session, "assistant", kickoff_text,
            external_id: kickoff_meta[:external_id],
            delivery_status: kickoff_meta[:status],
            metadata: %{"kind" => "handshake_kickoff"}
          )

        {:ok, _} =
          Messaging.update_connection(connection, %{
            vcard_sent_at: vcard_sent_at || connection.vcard_sent_at,
            last_outbound_at: now()
          })

        Messaging.broadcast_session_updated(session.id)
        :ok
    end
  end

  defp handle_conversation_turn(
         true_user,
         active_user,
         me_file,
         from_number,
         content,
         external_id,
         connection,
         existing_msg
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case ensure_inbound_message(session, content, external_id, existing_msg, %{}) do
      :duplicate ->
        :ok

      {:ok, _user_msg} ->
        now = now()
        had_pending_proposal? = not is_nil(connection.pending_tag_proposal)

        {:ok, connection} =
          Messaging.update_connection(connection, %{
            last_inbound_at: now,
            consecutive_unanswered_alerts: 0,
            backoff_until: nil
          })

        {:ok, connection} = Onboarding.reset_checkin_backoff(connection)

        Messaging.broadcast_session_updated(session.id)

        case Qai.grant_status(true_user.id, me_file.id) do
          :revoked ->
            reply_revoked_grant(true_user, active_user, connection, session, from_number)

          status ->
            grant =
              case status do
                {:active, active_grant} ->
                  active_grant

                :none ->
                  case Qai.enable(me_file.id, true_user.id) do
                    {:ok, created_grant} -> created_grant
                    _ -> nil
                  end
              end

            cond do
              had_pending_proposal? and
                  Tools.confirms_pending_proposal?(connection.pending_tag_proposal, content) ->
                handle_fast_tag_confirmation(
                  true_user,
                  active_user,
                  me_file,
                  grant,
                  connection,
                  session,
                  from_number
                )

              had_pending_proposal? and Tools.later_confirmation?(content) ->
                handle_fast_tag_deferral(
                  true_user,
                  active_user,
                  me_file,
                  grant,
                  connection,
                  session,
                  from_number
                )

              had_pending_proposal? and Tools.negative_confirmation?(content) ->
                {:ok, _} = Tools.dismiss_pending_tag_proposal(me_file, connection)

                deliver_assistant_reply(
                  true_user,
                  active_user,
                  connection,
                  session,
                  from_number,
                  Tools.skip_reply(),
                  metadata: %{"kind" => "tag_declined_fast_path"}
                )

              Tools.done_for_now?(content) and
                  (connection.onboarding_state || %{})["status"] != "in_progress" ->
                deliver_assistant_reply(
                  true_user,
                  active_user,
                  connection,
                  session,
                  from_number,
                  Tools.finish_tagging(active_user, me_file, grant, connection),
                  metadata: %{"kind" => "tagging_paused"}
                )

              id = TagPolicy.mentioned_topic(content) ->
                deliver_assistant_reply(
                  true_user,
                  active_user,
                  connection,
                  session,
                  from_number,
                  TagPolicy.handoff(id),
                  metadata: %{"kind" => "builder_handoff"}
                )

              not had_pending_proposal? and
                (connection.onboarding_state || %{})["status"] == "in_progress" and
                  Onboarding.onboarding_bailout?(content) ->
                {:ok, connection, reply} = Onboarding.defer_onboarding(connection, now)

                deliver_assistant_reply(
                  true_user,
                  active_user,
                  connection,
                  session,
                  from_number,
                  reply,
                  metadata: %{"kind" => "onboarding_deferred"}
                )

              true ->
                run_llm_conversation_turn(
                  true_user,
                  active_user,
                  me_file,
                  grant,
                  connection,
                  session,
                  from_number,
                  content,
                  had_pending_proposal?
                )
            end
        end
    end
  end

  defp reply_revoked_grant(true_user, active_user, connection, session, from_number) do
    deliver_assistant_reply(
      true_user,
      active_user,
      connection,
      session,
      from_number,
      "Your Qai access is turned off right now in Qadabra. Re-enable Qai in the app whenever you want to chat again.\n#{public_url("/go/qai")}",
      metadata: %{"kind" => "grant_revoked_notice"}
    )
  end

  defp handle_fast_tag_confirmation(
         true_user,
         active_user,
         me_file,
         grant,
         connection,
         session,
         from_number
       ) do
    reply_text =
      case Tools.commit_pending_tag_proposal(active_user, me_file, grant, connection) do
        {:builder, id} ->
          TagPolicy.handoff(id)

        {:ok, result} ->
          Tools.format_fast_confirmation_reply(result, me_file.id)

        {:error, :quality_confirm_failed} ->
          "Could not save that confirmation right now — please try again in MeFile."

        {:error, :no_pending_proposal} ->
          "No pending MeFile tag found right now."
      end

    deliver_assistant_reply(
      true_user,
      active_user,
      connection,
      session,
      from_number,
      reply_text,
      metadata: %{"kind" => "tag_confirmed_fast_path"}
    )
  end

  defp handle_fast_tag_deferral(
         true_user,
         active_user,
         me_file,
         grant,
         connection,
         session,
         from_number
       ) do
    reply_text =
      case Tools.defer_pending_tag_proposal(me_file, grant, connection) do
        {:builder, id} ->
          TagPolicy.handoff(id)

        {:ok, %{trait_name: trait_name, names: names}} ->
          Tools.later_reply(trait_name, names)

        {:error, :no_pending_proposal} ->
          "No pending MeFile tag found right now."
      end

    deliver_assistant_reply(
      true_user,
      active_user,
      connection,
      session,
      from_number,
      reply_text,
      metadata: %{"kind" => "tag_deferred_fast_path"}
    )
  end

  defp run_llm_conversation_turn(
         true_user,
         active_user,
         me_file,
         grant,
         connection,
         session,
         from_number,
         content,
         had_pending_proposal?
       ) do
    case RateLimiter.check_turn(me_file.id, :messages) do
      {:error, :burst_limit} ->
        deliver_assistant_reply(
          true_user,
          active_user,
          connection,
          session,
          from_number,
          "Give me just a minute — you're sending messages faster than I can keep up. Text me again in a moment.",
          metadata: %{"kind" => "burst_limit_notice"}
        )

      {:error, :daily_limit} ->
        deliver_assistant_reply(
          true_user,
          active_user,
          connection,
          session,
          from_number,
          "You've reached today's Qai Messages chat limit. Keep chatting in the Qadabra app (#{public_url("/qai")}) or check live ads (#{public_url("/ads")}). Commands like PAUSE and START still work anytime.",
          metadata: %{"kind" => "daily_limit_notice"}
        )

      :ok ->
        t0 = System.monotonic_time(:millisecond)

        typing_task =
          Task.async(fn ->
            _ = Messaging.send_typing_indicator(from_number)
          end)

        context = TagPolicy.reply_context(grant)

        transcript =
          session.id
          |> Sessions.list_recent_messages(16)
          |> TagPolicy.for_model(context)
          |> Enum.filter(fn msg ->
            msg.content != "" and (msg.metadata || %{})["kind"] != "command"
          end)
          |> Enum.map(&%{role: &1.role, content: strip_proxy_prefix(&1.content)})
          |> normalize_transcript()

        system_prompt =
          case grant do
            nil ->
              "You are Qai, the user's concise Qadabra AI concierge over text messaging."

            active_grant ->
              case Qai.messages_system_prompt(active_grant,
                     pending_tag_proposal: connection.pending_tag_proposal,
                     connection: connection,
                     true_user: true_user
                   ) do
                {:ok, prompt} -> prompt
                {:degraded, prompt, _reason} -> prompt
              end
          end

        t_prompt = System.monotonic_time(:millisecond)

        reply_result =
          Router.complete_conversation(transcript,
            tier: Messaging.messages_tier(),
            max_tokens: Messaging.messages_max_tokens(),
            wall_clock_timeout_ms: @ai_wall_clock_timeout_ms,
            system: system_prompt,
            session_id: session.id,
            tools: Tools.definitions(),
            tool_handler:
              Tools.handler(active_user, me_file, grant, connection,
                latest_user_message: content,
                had_pending_proposal?: had_pending_proposal?,
                true_user: true_user
              )
          )

        t_ai = System.monotonic_time(:millisecond)
        _ = Task.yield(typing_task, 100) || Task.shutdown(typing_task, :brutal_kill)

        Logger.info(
          "QaiMessages turn complete me_file_id=#{me_file.id} prompt_ms=#{t_prompt - t0} ai_ms=#{t_ai - t_prompt} total_ms=#{t_ai - t0}"
        )

        {reply_text, model, usage} =
          case reply_result do
            {:ok, %{content: text} = meta} when is_binary(text) and text != "" ->
              {TagPolicy.protect_reply(String.trim(text), :absolute), meta[:model],
               meta[:usage] || %{}}

            {:error, :wall_clock_timeout} ->
              Logger.warning("QaiMessages turn hit wall-clock cap me_file_id=#{me_file.id}")

              {"That took a bit too long on my end — text me again in a second and I'll pick right up.",
               nil, %{}}

            {:error, reason} ->
              Logger.error(
                "QaiMessages completion failed me_file_id=#{me_file.id} reason=#{sanitize_error_reason(reason)}"
              )

              {"I hit a quick snag thinking that through — try texting me again in a moment.",
               nil, %{}}

            _ ->
              {"Got your message! Text me if you want to check Sponster ads or update your MeFile.",
               nil, %{}}
          end

        deliver_assistant_reply(
          true_user,
          active_user,
          connection,
          session,
          from_number,
          reply_text,
          metadata: context,
          model: model,
          usage: usage
        )
    end
  end

  defp deliver_assistant_reply(
         true_user,
         active_user,
         connection,
         session,
         from_number,
         reply_text,
         opts
       ) do
    clean_reply_text = strip_proxy_prefix(reply_text)

    outbound_messages =
      Messaging.prepare_outbound_messages(clean_reply_text, true_user, active_user)

    outbound_meta =
      case Messaging.send_outbound_messages(from_number, outbound_messages) do
        {:ok, meta} -> meta
        {:error, _} -> %{external_id: nil, status: "error"}
      end

    {:ok, assistant_msg} =
      Sessions.add_message(session, "assistant", redact_signin_tokens(clean_reply_text),
        model: Keyword.get(opts, :model),
        usage: Keyword.get(opts, :usage),
        external_id: outbound_meta[:external_id],
        delivery_status: outbound_meta[:status],
        metadata: Keyword.get(opts, :metadata, %{})
      )

    {:ok, _} = Messaging.update_connection(connection, %{last_outbound_at: now()})
    Messaging.broadcast_session_updated(session.id, assistant_msg)
    :ok
  end

  # When retrying a previously persisted (but unanswered) inbound message, reuse
  # it instead of inserting a duplicate row; stamp any command/handshake metadata.
  defp ensure_inbound_message(_session, _content, _external_id, %Message{} = existing, metadata) do
    if metadata != %{} do
      merged = Map.merge(existing.metadata || %{}, metadata)

      existing
      |> Message.changeset(%{metadata: merged})
      |> Repo.update()
    else
      {:ok, existing}
    end
  end

  defp ensure_inbound_message(session, content, external_id, nil, metadata) do
    case Sessions.add_message(session, "user", content,
           external_id: external_id,
           delivery_status: "received",
           metadata: metadata
         ) do
      {:ok, msg} ->
        {:ok, msg}

      {:error, %Ecto.Changeset{errors: errors}} ->
        if Keyword.has_key?(errors, :external_id) do
          :duplicate
        else
          {:error, errors}
        end
    end
  end

  defp mark_message_handled(nil, _extra), do: :ok

  defp mark_message_handled(%Message{} = msg, extra) do
    merged = Map.merge(msg.metadata || %{}, Map.put(extra, "handled", true))
    _ = msg |> Message.changeset(%{metadata: merged}) |> Repo.update()
    :ok
  end

  defp enable_qai_preferences(me_file_id) do
    case Notifications.get_preference(me_file_id, "qai_messages", "ad_count") do
      nil ->
        Notifications.update_preference(me_file_id, "qai_messages", "ad_count", %{
          enabled: true,
          preferred_hours: [9, 18],
          quiet_hours_start: ~T[22:00:00],
          quiet_hours_end: ~T[07:00:00]
        })

      _pref ->
        Notifications.update_preference(me_file_id, "qai_messages", "ad_count", %{enabled: true})
    end
  end

  defp sanitize_error_reason({:http, status, _body}), do: "http_#{status}"
  defp sanitize_error_reason({:transport, %mod{}}), do: "transport_#{inspect(mod)}"
  defp sanitize_error_reason(atom) when is_atom(atom), do: Atom.to_string(atom)
  defp sanitize_error_reason(_), do: "error"

  defp strip_proxy_prefix(text) when is_binary(text) do
    text
    |> String.replace(~r/\A(?:\[Proxy: @[^\]]+\]\s*)+/, "")
    |> String.replace(~r/(?:\s*\[Proxy: @[^\]]+\])+\z/, "")
  end

  defp strip_proxy_prefix(other), do: other

  defp redact_signin_tokens(text) when is_binary(text) do
    String.replace(text, ~r|/go/signin/[A-Za-z0-9_-]+|, "/go/signin/[redacted]")
  end

  defp redact_signin_tokens(other), do: other

  defp normalize_transcript(messages) do
    messages
    |> Enum.reduce([], fn
      %{role: role, content: content}, [%{role: role, content: prev} | rest] ->
        [%{role: role, content: prev <> "\n\n" <> content} | rest]

      msg, acc ->
        [msg | acc]
    end)
    |> Enum.reverse()
    |> Enum.drop_while(&(&1.role != "user"))
  end

  defp normalize_external_id(id) when is_binary(id) do
    case String.trim(id) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_external_id(_), do: nil

  defp normalize_command(content) do
    content
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/[^\w]/, "")
  end

  defp public_url(path) do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}#{path}"
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
