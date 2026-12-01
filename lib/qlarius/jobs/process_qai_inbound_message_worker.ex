defmodule Qlarius.Jobs.ProcessQaiInboundMessageWorker do
  @moduledoc """
  Processes an inbound text message sent to Qai:
    1. Matches sender phone against `users.mobile_number_hash` (`true_user`),
       then resolves the active persona (`User.active_proxy_user_or_self/1`)
       and its `MeFile`.
    2. Handles unregistered numbers with a rate-limited `/connect` invite.
    3. Handles zero-LLM instant commands (STOP, START, PAUSE, FORGET).
    4. Runs the first-time "Yo Qai" handshake (enables MeCP grant under
       `true_user` for the active `me_file`, seeds `me_file` `qai_messages`
       preferences, sends welcome bubble + `Qai.vcf` card).
    5. Runs ongoing 2-way Qai concierge turns via `Qai.Router.complete_conversation/2`.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3

  require Logger

  alias Qlarius.Auth
  alias Qlarius.Notifications
  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.{Connection, Tools}
  alias Qlarius.Qai.{Router, Sessions}

  @stop_words MapSet.new(~w(stop unsubscribe optout cancel quit end))
  @start_words MapSet.new(~w(start resume unstop))
  @pause_words MapSet.new(~w(pause quiet mute))
  @forget_words MapSet.new(~w(forget clear reset))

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
  def perform(%Oban.Job{args: args}) do
    from_number = Auth.normalize_phone(args["from_number"] || "")
    content = String.trim(args["content"] || "")
    external_id = normalize_external_id(args["external_id"])
    provider = args["provider"] || Messaging.adapter().provider_name()

    if external_id && Sessions.message_exists_by_external_id?(external_id) do
      :ok
    else
      case Messaging.resolve_active_target_for_phone(from_number) do
        :not_found ->
          handle_unregistered_sender(from_number)

        {:ok, target} ->
          handle_registered_sender(target, from_number, content, external_id, provider)
      end
    end
  end

  defp handle_unregistered_sender(from_number) do
    case Hammer.check_rate("qai_unregistered:#{from_number}", 86_400_000, 3) do
      {:allow, _count} ->
        connect_url = public_url("/connect")

        _ =
          Messaging.send_message(
            from_number,
            "Yo! I'm Qai, the Qadabra AI concierge. I don't recognize this number yet — set up your Qadabra account in 60 seconds and text me right back: #{connect_url}"
          )

        :ok

      {:deny, _limit} ->
        :ok
    end
  end

  defp handle_registered_sender(
         %{true_user: true_user, active_user: active_user, me_file: me_file} = target,
         from_number,
         content,
         external_id,
         provider
       ) do
    normalized_cmd = normalize_command(content)
    connection = Messaging.get_connection_by_me_file(me_file.id)

    cond do
      MapSet.member?(@stop_words, normalized_cmd) ->
        handle_stop(target, from_number, content, external_id, normalized_cmd, connection)

      MapSet.member?(@start_words, normalized_cmd) ->
        handle_start(
          target,
          from_number,
          content,
          external_id,
          normalized_cmd,
          connection,
          provider
        )

      MapSet.member?(@pause_words, normalized_cmd) ->
        handle_pause(target, from_number, content, external_id, normalized_cmd, connection)

      MapSet.member?(@forget_words, normalized_cmd) ->
        handle_forget(target, from_number, content, external_id, normalized_cmd, connection)

      is_nil(connection) or is_nil(connection.connected_at) ->
        handle_first_handshake(
          true_user,
          active_user,
          me_file,
          from_number,
          content,
          external_id,
          provider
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
            provider
          )
        else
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
          connection
        )
    end
  end

  defp handle_stop(
         %{true_user: true_user, active_user: active_user, me_file: me_file},
         from_number,
         content,
         external_id,
         normalized_cmd,
         connection
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case claim_inbound_message(session, content, external_id, %{
           "kind" => "command",
           "command" => normalized_cmd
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

  defp handle_start(
         %{true_user: true_user, active_user: active_user, me_file: me_file},
         from_number,
         content,
         external_id,
         normalized_cmd,
         connection,
         provider
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case claim_inbound_message(session, content, external_id, %{
           "kind" => "command",
           "command" => normalized_cmd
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
         connection
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    case claim_inbound_message(session, content, external_id, %{
           "kind" => "command",
           "command" => normalized_cmd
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
         connection
       ) do
    with :ok <- claim_forget_window(external_id),
         {:ok, session} <- Sessions.get_or_create_messages_session(me_file.id),
         {:ok, _} <-
           claim_inbound_message(session, content, external_id, %{
             "kind" => "command",
             "command" => normalized_cmd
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
    case Hammer.check_rate("qai_forget:#{external_id}", 300_000, 1) do
      {:allow, _} -> :ok
      {:deny, _} -> :duplicate
    end
  end

  defp handle_first_handshake(
         true_user,
         active_user,
         me_file,
         from_number,
         content,
         external_id,
         provider
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    # Atomically claim this external_id BEFORE sending any outbound message so
    # two concurrent webhook deliveries can never double-send welcome bubbles.
    case claim_inbound_message(session, content, external_id, %{"kind" => "handshake"}) do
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

        _ = ensure_qai_grant(true_user, me_file)
        enable_qai_preferences(me_file.id)

        summary = Tools.sponster_summary(me_file)

        offer_line =
          if summary.ad_count > 0 do
            plural = if summary.ad_count == 1, do: "ad", else: "ads"

            "\n\nBy the way, you already have #{summary.ad_count} Sponster #{plural} ready (~$#{summary.total_value}): #{summary.ads_url}"
          else
            ""
          end

        clean_welcome_text =
          "Yo #{active_user.alias}! I'm Qai — your Qadabra concierge. Save my contact card below so you always know it's me.\n\nI'll only text when it's worth your time (like when Sponster ads are ready), and you can text me anytime to check offers, update your MeFile, or say PAUSE or STOP." <>
            offer_line

        welcome_text = Messaging.maybe_prefix_proxy(clean_welcome_text, true_user, active_user)

        outbound_meta =
          case Messaging.send_message(from_number, welcome_text) do
            {:ok, meta} -> meta
            {:error, _} -> %{external_id: nil, status: "error"}
          end

        {:ok, _} =
          Sessions.add_message(session, "assistant", clean_welcome_text,
            external_id: outbound_meta[:external_id],
            delivery_status: outbound_meta[:status],
            metadata: %{"kind" => "handshake_welcome"}
          )

        vcard_sent_at =
          case Messaging.send_contact_card(from_number) do
            {:ok, _} -> now()
            {:error, _} -> nil
          end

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
         connection
       ) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

    # Atomically claim this external_id BEFORE invoking the LLM or sending a reply.
    case claim_inbound_message(session, content, external_id, %{}) do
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

        grant = ensure_qai_grant(true_user, me_file)
        Messaging.broadcast_session_updated(session.id)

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
    case check_daily_llm_turn_limit(me_file.id) do
      :deny ->
        deliver_assistant_reply(
          true_user,
          active_user,
          connection,
          session,
          from_number,
          "You've reached today's Qai Messages chat limit. Keep chatting in the Qadabra app (#{public_url("/qai")}) or check live ads (#{public_url("/ads")}). Commands like PAUSE and START still work anytime.",
          metadata: %{"kind" => "daily_limit_notice"}
        )

      :allow ->
        typing_task =
          Task.async(fn ->
            _ = Messaging.send_typing_indicator(from_number)
          end)

        transcript =
          session.id
          |> Sessions.list_recent_messages(10)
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
                     connection: connection
                   ) do
                {:ok, prompt} -> prompt
                {:degraded, prompt, _reason} -> prompt
              end
          end

        reply_result =
          Router.complete_conversation(transcript,
            tier: Messaging.messages_tier(),
            max_tokens: Messaging.messages_max_tokens(),
            system: system_prompt,
            session_id: session.id,
            tools: Tools.definitions(),
            tool_handler:
              Tools.handler(active_user, me_file, grant, connection,
                latest_user_message: content,
                had_pending_proposal?: had_pending_proposal?
              )
          )

        _ = Task.yield(typing_task, 100) || Task.shutdown(typing_task, :brutal_kill)

        {reply_text, model, usage} =
          case reply_result do
            {:ok, %{content: text} = meta} when is_binary(text) and text != "" ->
              {String.trim(text), meta[:model], meta[:usage] || %{}}

            {:error, reason} ->
              Logger.error("Qai Messages completion failed: #{inspect(reason)}")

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
      Sessions.add_message(session, "assistant", clean_reply_text,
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

  defp check_daily_llm_turn_limit(me_file_id) do
    case Hammer.check_rate(
           "qai_messages_llm:#{me_file_id}",
           86_400_000,
           Messaging.daily_llm_turn_limit()
         ) do
      {:allow, _} -> :allow
      {:deny, _} -> :deny
    end
  end

  defp claim_inbound_message(session, content, external_id, metadata) do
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

  defp ensure_qai_grant(true_user, me_file) do
    case Qai.active_grant(true_user.id, me_file.id) do
      nil ->
        case Qai.enable(me_file.id, true_user.id) do
          {:ok, grant} -> grant
          _ -> nil
        end

      grant ->
        grant
    end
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

  defp strip_proxy_prefix(text) when is_binary(text) do
    text
    |> String.replace(~r/\A(?:\[Proxy: @[^\]]+\]\s*)+/, "")
    |> String.replace(~r/(?:\s*\[Proxy: @[^\]]+\])+\z/, "")
  end

  defp strip_proxy_prefix(other), do: other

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
