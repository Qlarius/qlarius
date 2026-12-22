defmodule QlariusWeb.QaiLive do
  @moduledoc """
  Qai: the private chat surface inside the consumer app.

  First open shows the opt-in card; enabling creates Qai's MeCP grant (the
  same consent shape connectors use, revocable from AI Connectors). Chats are
  fleeting by default with a preserve toggle, stream token by token, and can
  be stopped or regenerated. The MeFile capsule is fetched through the MeCP
  gateway on each turn, so every read is logged
  and budgeted like any other counterparty's.

  Streaming runs in a linked Task; deltas arrive as `{:qai_delta, text}`
  messages, the Task's return carries the final result, and Stop simply kills
  the Task and finalizes the partial transcript.
  """

  use QlariusWeb, :live_view

  alias Qlarius.Qai
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.{Connection, Tools}
  alias Qlarius.Qai.{RateLimiter, Router, Session, Sessions, TagPolicy}
  alias Qlarius.YouData.Traits

  @max_web_transcript_messages 24
  @default_web_max_tokens 2048

  on_mount {QlariusWeb.DetectMobile, :detect_mobile}

  @impl true
  def mount(_params, _session, socket) do
    me_file = socket.assigns.current_scope.user.me_file
    me_file_id = me_file.id
    qai_connection = Messaging.get_connection_by_me_file(me_file_id)
    messages_session = Sessions.get_messages_session(me_file_id)

    if connected?(socket) do
      Messaging.subscribe_me_file(me_file_id)
      if messages_session, do: Messaging.subscribe_session(messages_session.id)
    end

    socket =
      socket
      |> assign(:page_title, "Qai")
      |> assign(:configured, Router.configured?())
      |> assign(:categories, Traits.list_trait_categories())
      |> assign(:session, nil)
      |> assign(:messages, [])
      |> assign(:stream, nil)
      |> assign(:title_task, nil)
      |> assign(:last_titled_turn_count, 0)
      |> assign(:degraded, false)
      |> assign(:show_history, false)
      |> assign(:composer_error, nil)
      |> assign(:qai_connection, qai_connection)
      |> assign(:messages_session, messages_session)
      |> assign(:subscribed_messages_session_id, messages_session && messages_session.id)
      |> assign_grant()
      |> assign_sessions()

    {:ok, socket}
  end

  ## Events

  # Pushed by the app-global referral JS hook to every LiveView; ignored here.
  @impl true
  def handle_event("referral_code_from_storage", _params, socket) do
    {:noreply, socket}
  end

  # Pushed by the HiPagePWADetect hook wrapping this page.
  def handle_event("pwa_detected", params, socket) do
    QlariusWeb.PWAHelpers.handle_pwa_detection(socket, params)
  end

  def handle_event("enable_qai", params, socket) do
    selected = parse_category_ids(params)
    all_ids = Enum.map(socket.assigns.categories, & &1.id)

    # All checked (the default) → full scope. Any tap-off → explicit allowlist
    # of the remaining checked categories (empty list = none).
    attrs =
      if MapSet.new(selected) == MapSet.new(all_ids) do
        %{}
      else
        %{category_ids: selected}
      end

    case Qai.enable(me_file(socket).id, socket.assigns.current_scope.true_user.id, attrs) do
      {:ok, _grant} ->
        {:noreply, socket |> assign_grant() |> put_flash(:info, "Qai is ready.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not enable Qai. Try again.")}
    end
  end

  def handle_event("send", %{"message" => text}, socket) do
    text = String.trim(text || "")

    cond do
      socket.assigns.stream != nil or text == "" ->
        {:noreply, socket}

      socket.assigns.grant == nil ->
        {:noreply, socket}

      true ->
        socket = ensure_session(socket)
        fleet_hours = Sessions.fleeting_hours(me_file(socket))

        {:ok, _} =
          Sessions.add_message(socket.assigns.session, "user", text,
            fleet_after_hours: fleet_hours
          )

        {:noreply,
         socket
         |> assign(:composer_error, nil)
         |> reload_messages()
         |> start_stream()
         # The composer field is phx-update="ignore" (it keeps focus, so a phone
         # keyboard stays up); its hook clears it once the message is taken.
         |> push_event("qai:composer_reset", %{})}
    end
  end

  def handle_event("stop", _params, socket) do
    {:noreply, stop_stream(socket)}
  end

  def handle_event("regenerate", _params, socket) do
    with nil <- socket.assigns.stream,
         %Session{} = session <- socket.assigns.session,
         [%{role: "assistant"} | _] <- Enum.reverse(socket.assigns.messages) do
      :ok = Sessions.delete_last_assistant_message(session.id)

      {:noreply,
       socket
       |> reload_messages()
       |> start_stream()}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("new_chat", _params, socket) do
    {:noreply,
     socket
     |> stop_stream()
     |> maybe_generate_title(:leave)
     |> assign(:session, nil)
     |> assign(:messages, [])
     |> assign(:last_titled_turn_count, 0)
     |> assign(:degraded, false)
     |> assign(:show_history, false)}
  end

  def handle_event("open_session", %{"id" => id}, socket) do
    case Sessions.get_session(String.to_integer(id), me_file(socket).id) do
      nil ->
        {:noreply, assign_sessions(socket)}

      session ->
        socket =
          socket
          |> stop_stream()
          |> maybe_generate_title(:leave)
          |> assign(:session, session)
          |> assign(:degraded, false)
          |> assign(:show_history, false)
          |> reload_messages()

        titled_turns =
          if is_binary(session.title) and session.title != "",
            do: user_turn_count(socket.assigns.messages),
            else: 0

        {:noreply, assign(socket, :last_titled_turn_count, titled_turns)}
    end
  end

  def handle_event("open_messages_thread", _params, socket) do
    {:ok, session} = Sessions.get_or_create_messages_session(me_file(socket).id)
    socket = maybe_subscribe_messages_session(socket, session)

    {:noreply,
     socket
     |> stop_stream()
     |> maybe_generate_title(:leave)
     |> assign(:messages_session, session)
     |> assign(:session, session)
     |> assign(:last_titled_turn_count, 0)
     |> assign(:degraded, false)
     |> assign(:show_history, false)
     |> reload_messages()}
  end

  def handle_event("toggle_history", _params, socket) do
    {:noreply, socket |> assign_sessions() |> assign(:show_history, !socket.assigns.show_history)}
  end

  # The chat list is the shell's slide-over; its back button sends this.
  def handle_event("close_slide_over", _params, socket) do
    {:noreply, assign(socket, :show_history, false)}
  end

  # Pushed by the CopyToClipboard hook on a reply's Copy button.
  def handle_event("copy_success", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("toggle_preserve", _params, socket) do
    case socket.assigns.session do
      nil ->
        {:noreply, socket}

      %Session{channel: "messages"} ->
        {:noreply, socket}

      session ->
        fleet_hours = Sessions.fleeting_hours(me_file(socket))

        {:ok, session} =
          if Session.preserved?(session),
            do: Sessions.fleet_session(session, fleet_after_hours: fleet_hours),
            else: Sessions.preserve_session(session)

        socket =
          socket
          |> assign(:session, session)
          |> assign_sessions()

        socket =
          if Session.preserved?(session),
            do: maybe_generate_title(socket, :preserve),
            else: socket

        {:noreply, socket}
    end
  end

  def handle_event("delete_session", %{"id" => id}, socket) do
    with %Session{} = session <- Sessions.get_session(String.to_integer(id), me_file(socket).id) do
      {:ok, _} = Sessions.delete_session(session)
    end

    socket =
      if socket.assigns.session && to_string(socket.assigns.session.id) == id do
        socket
        |> stop_stream()
        |> assign(:session, nil)
        |> assign(:messages, [])
      else
        socket
      end

    {:noreply, assign_sessions(socket)}
  end

  ## Stream lifecycle

  @impl true
  def handle_info({:qai_delta, text}, socket) do
    case socket.assigns.stream do
      nil -> {:noreply, socket}
      stream -> {:noreply, assign(socket, :stream, %{stream | parts: [text | stream.parts]})}
    end
  end

  def handle_info(:qai_reset, socket) do
    case socket.assigns.stream do
      nil -> {:noreply, socket}
      stream -> {:noreply, assign(socket, :stream, %{stream | parts: []})}
    end
  end

  def handle_info({ref, result}, socket) when is_reference(ref) do
    Process.demonitor(ref, [:flush])

    cond do
      match?(%{task: %Task{ref: ^ref}}, socket.assigns.stream) ->
        {:noreply, finish_stream(socket, result)}

      match?(%{ref: ^ref}, socket.assigns.title_task) ->
        {:noreply, apply_title(socket, result)}

      true ->
        {:noreply, socket}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, socket) do
    cond do
      match?(%{task: %Task{ref: ^ref}}, socket.assigns.stream) ->
        {:noreply, finish_stream(socket, {:error, {:crashed, reason}})}

      match?(%{ref: ^ref}, socket.assigns.title_task) ->
        {:noreply, assign(socket, :title_task, nil)}

      true ->
        {:noreply, socket}
    end
  end

  def handle_info({:qai_connection_updated, %Connection{} = conn}, socket) do
    messages_session = Sessions.get_messages_session(me_file(socket).id)

    socket =
      socket
      |> assign(:qai_connection, conn)
      |> assign(:messages_session, messages_session)
      |> maybe_subscribe_messages_session(messages_session)

    {:noreply, socket}
  end

  def handle_info({:qai_messages_updated, session_id, _message}, socket) do
    socket =
      if socket.assigns.session && socket.assigns.session.id == session_id do
        reload_messages(socket)
      else
        socket
      end

    {:noreply, assign_sessions(socket)}
  end

  defp ensure_session(%{assigns: %{session: nil}} = socket) do
    fleet_hours = Sessions.fleeting_hours(me_file(socket))

    {:ok, session} =
      Sessions.create_session(me_file(socket).id, %{fleet_after_hours: fleet_hours})

    socket |> assign(:session, session) |> assign_sessions()
  end

  defp ensure_session(socket), do: socket

  defp maybe_subscribe_messages_session(socket, %Session{id: id}) do
    if connected?(socket) and socket.assigns[:subscribed_messages_session_id] != id do
      Messaging.subscribe_session(id)
      assign(socket, :subscribed_messages_session_id, id)
    else
      socket
    end
  end

  defp maybe_subscribe_messages_session(socket, _), do: socket

  defp start_stream(socket) do
    session = socket.assigns.session

    case List.last(socket.assigns.messages) do
      %{role: "user", metadata: %{"builder_trait_id" => id}} ->
        style = if Session.messages_channel?(session), do: :absolute, else: :relative

        complete_instant_messages_reply(socket, TagPolicy.handoff(id, style), %{
          "kind" => "builder_handoff"
        })

      %{metadata: %{"stale_topic_policy" => true}} ->
        assign(socket, :composer_error, "Please send a new message to continue.")

      _ ->
        if Session.messages_channel?(session),
          do: start_messages_channel_turn(socket),
          else: start_web_stream(socket)
    end
  end

  defp start_messages_channel_turn(socket) do
    mf = me_file(socket)
    active_user = socket.assigns.current_scope.user
    grant = socket.assigns.grant
    connection = Messaging.get_connection_by_me_file(mf.id) || socket.assigns[:qai_connection]
    had_pending? = not is_nil(connection) and not is_nil(connection.pending_tag_proposal)

    latest_user_message =
      socket.assigns.messages
      |> Enum.reverse()
      |> Enum.find_value("", fn msg -> if msg.role == "user", do: msg.content end)

    cond do
      had_pending? and
          Tools.confirms_pending_proposal?(connection.pending_tag_proposal, latest_user_message) ->
        reply =
          case Tools.commit_pending_tag_proposal(active_user, mf, grant, connection) do
            {:builder, id} ->
              TagPolicy.handoff(id)

            {:ok, result} ->
              Tools.format_fast_confirmation_reply(result, mf.id)

            {:error, :quality_confirm_failed} ->
              "Could not save that confirmation right now — please try again in MeFile."

            {:error, :no_pending_proposal} ->
              "No pending MeFile tag found right now."
          end

        complete_instant_messages_reply(socket, reply, %{"kind" => "tag_confirmed_fast_path"})

      had_pending? and Tools.later_confirmation?(latest_user_message) ->
        reply =
          case Tools.defer_pending_tag_proposal(mf, grant, connection) do
            {:builder, id} ->
              TagPolicy.handoff(id)

            {:ok, %{trait_name: trait_name, names: names}} ->
              Tools.later_reply(trait_name, names)

            {:error, :no_pending_proposal} ->
              "No pending MeFile tag found right now."
          end

        complete_instant_messages_reply(socket, reply, %{"kind" => "tag_deferred_fast_path"})

      had_pending? and Tools.negative_confirmation?(latest_user_message) ->
        {:ok, _} = Tools.dismiss_pending_tag_proposal(mf, connection)

        complete_instant_messages_reply(socket, Tools.skip_reply(), %{
          "kind" => "tag_declined_fast_path"
        })

      Tools.done_for_now?(latest_user_message) ->
        reply = Tools.finish_tagging(active_user, mf, grant, connection)
        complete_instant_messages_reply(socket, reply, %{"kind" => "tagging_paused"})

      true ->
        start_messages_stream(
          socket,
          active_user,
          mf,
          grant,
          connection,
          latest_user_message,
          had_pending?
        )
    end
  end

  defp complete_instant_messages_reply(socket, reply_text, metadata) do
    session = socket.assigns.session

    {:ok, _} =
      Sessions.add_message(session, "assistant", reply_text, metadata: metadata)

    maybe_mirror_to_messages(socket, reply_text)

    socket
    |> assign(:qai_connection, Messaging.get_connection_by_me_file(me_file(socket).id))
    |> reload_messages()
  end

  defp start_messages_stream(
         socket,
         active_user,
         mf,
         grant,
         connection,
         latest_user_message,
         had_pending?
       ) do
    case RateLimiter.check_turn(mf.id, :messages) do
      {:error, reason} ->
        assign(socket, :composer_error, rate_limit_error_message(reason))

      :ok ->
        session = socket.assigns.session
        context = TagPolicy.reply_context(grant)

        {system, degraded?} =
          case Qai.messages_system_prompt(grant,
                 pending_tag_proposal: connection && connection.pending_tag_proposal,
                 connection: connection
               ) do
            {:ok, prompt} -> {prompt, false}
            {:degraded, prompt, _reason} -> {prompt, true}
          end

        transcript =
          socket.assigns.messages
          |> TagPolicy.for_model(context)
          |> Enum.filter(fn msg ->
            msg.content != "" and (msg.metadata || %{})["kind"] != "command"
          end)
          |> Enum.take(-16)
          |> Enum.map(&%{role: &1.role, content: &1.content})

        tier = Messaging.messages_tier()

        {:ok, draft} =
          Sessions.add_message(session, "assistant", "",
            model: Router.model_for(tier),
            metadata: context
          )

        lv = self()
        true_user = socket.assigns.current_scope.true_user || active_user

        task =
          Task.async(fn ->
            Router.stream_conversation(
              transcript,
              [
                tier: tier,
                max_tokens: Messaging.messages_max_tokens(),
                wall_clock_timeout_ms: 85_000,
                final_round_only: true,
                system: system,
                session_id: session.id,
                tools: Tools.definitions(),
                tool_handler:
                  Tools.handler(active_user, mf, grant, connection,
                    latest_user_message: latest_user_message,
                    had_pending_proposal?: had_pending?,
                    true_user: true_user
                  )
              ],
              fn
                {:delta, text} -> send(lv, {:qai_delta, text})
                :reset -> send(lv, :qai_reset)
              end
            )
          end)

        socket
        |> assign(:degraded, degraded?)
        |> assign(:stream, %{
          task: task,
          parts: [],
          draft: draft,
          topics: TagPolicy.private_topics()
        })
    end
  end

  defp start_web_stream(socket) do
    case RateLimiter.check_turn(me_file(socket).id, :web) do
      {:error, reason} ->
        assign(socket, :composer_error, rate_limit_error_message(reason))

      :ok ->
        # A trait may have been reclassified since the previous turn.
        context = TagPolicy.reply_context(socket.assigns.grant)

        {system, degraded?} =
          case Qai.system_prompt(socket.assigns.grant) do
            {:ok, prompt} -> {prompt, false}
            {:degraded, prompt, _reason} -> {prompt, true}
          end

        socket = assign(socket, :degraded, degraded?)
        session = socket.assigns.session

        transcript =
          socket.assigns.messages
          |> TagPolicy.for_model(context)
          |> Enum.filter(&(&1.content != ""))
          |> Enum.take(-@max_web_transcript_messages)
          |> Enum.map(&%{role: &1.role, content: &1.content})

        {:ok, draft} =
          Sessions.add_message(session, "assistant", "",
            model: Router.model_for(:frontier),
            metadata: context
          )

        lv = self()
        grant = socket.assigns.grant

        task =
          Task.async(fn ->
            Router.stream_conversation(
              transcript,
              [
                system: system,
                session_id: session.id,
                max_tokens: web_max_tokens(),
                wall_clock_timeout_ms: 110_000,
                final_round_only: true,
                # Same MeCP tool surface external connectors get, dispatched
                # in-process under Qai's grant (logged, budgeted, revocable).
                tools: Qai.tool_definitions(),
                tool_handler: Qai.tool_handler(grant)
              ],
              fn
                {:delta, text} -> send(lv, {:qai_delta, text})
                :reset -> send(lv, :qai_reset)
              end
            )
          end)

        assign(socket, :stream, %{
          task: task,
          parts: [],
          draft: draft,
          topics: TagPolicy.private_topics()
        })
    end
  end

  defp web_max_tokens do
    Application.get_env(:qlarius, :qai, [])
    |> Keyword.get(:web_max_tokens, @default_web_max_tokens)
  end

  defp rate_limit_error_message(:burst_limit),
    do: "Slow down a touch — you're sending messages very quickly. Try again in a moment."

  defp rate_limit_error_message(:daily_limit),
    do: "You've reached today's Qai chat limit. Check back tomorrow!"

  defp finish_stream(socket, result) do
    %{parts: parts, draft: draft} = socket.assigns.stream
    partial = parts |> Enum.reverse() |> IO.iodata_to_binary()

    case result do
      {:ok, %{content: content} = completed} ->
        style =
          if Session.messages_channel?(socket.assigns.session), do: :absolute, else: :relative

        content = TagPolicy.protect_reply(content, style)

        {:ok, _} =
          Sessions.finalize_message(draft, content,
            usage: completed.usage,
            model: completed.model
          )

        maybe_mirror_to_messages(socket, content)

        socket
        |> assign(:stream, nil)
        |> reload_messages()
        |> maybe_generate_title(:turn)

      {:error, reason} ->
        finalize_partial(draft, partial)

        socket
        |> assign(:composer_error, error_message(reason))
        |> assign(:stream, nil)
        |> reload_messages()
    end
  end

  defp stop_stream(%{assigns: %{stream: nil}} = socket), do: socket

  defp stop_stream(socket) do
    %{task: task, parts: parts, draft: draft} = socket.assigns.stream
    Task.shutdown(task, :brutal_kill)

    finalize_partial(draft, parts |> Enum.reverse() |> IO.iodata_to_binary())

    socket |> assign(:stream, nil) |> reload_messages()
  end

  defp finalize_partial(draft, ""), do: Qlarius.Repo.delete(draft)

  defp finalize_partial(draft, partial),
    do:
      Sessions.finalize_message(draft, TagPolicy.protect_reply(partial, :relative), stopped: true)

  defp maybe_mirror_to_messages(socket, content) do
    session = socket.assigns.session
    conn = socket.assigns[:qai_connection]
    scope = socket.assigns.current_scope
    active_user = scope.user
    true_user = scope.true_user || active_user
    phone = active_user.mobile_number_encrypted || true_user.mobile_number_encrypted

    if session && Session.messages_channel?(session) && Connection.active?(conn) &&
         is_binary(phone) && phone != "" do
      outbound_messages = Messaging.prepare_outbound_messages(content, true_user, active_user)
      _ = Messaging.send_outbound_messages(phone, outbound_messages)
      Messaging.broadcast_session_updated(session.id)
    end
  end

  defp maybe_generate_title(%{assigns: %{session: nil}} = socket, _trigger), do: socket

  defp maybe_generate_title(
         %{assigns: %{session: %Session{channel: "messages"}}} = socket,
         _trigger
       ),
       do: socket

  defp maybe_generate_title(%{assigns: %{title_task: %{}}} = socket, _trigger), do: socket

  defp maybe_generate_title(socket, trigger) do
    session = socket.assigns.session
    messages = socket.assigns.messages |> TagPolicy.protect_messages() |> TagPolicy.for_model()
    user_turns = user_turn_count(messages)
    last_titled = socket.assigns.last_titled_turn_count || 0

    if should_refresh_title?(session, user_turns, last_titled, trigger) do
      current_title =
        if length(messages) == length(socket.assigns.messages),
          do: TagPolicy.protect_title(session).title

      transcript =
        messages
        |> Enum.filter(&(&1.role in ["user", "assistant"] and &1.content != ""))
        |> Enum.map(&%{role: &1.role, content: &1.content})

      task =
        Task.async(fn ->
          Router.generate_title(transcript,
            session_id: session.id,
            current_title: current_title
          )
        end)

      assign(socket, :title_task, %{
        ref: task.ref,
        session_id: session.id,
        turn_count: user_turns
      })
    else
      socket
    end
  end

  defp should_refresh_title?(%Session{title: nil}, user_turns, _last_titled, _trigger) do
    user_turns >= 1
  end

  defp should_refresh_title?(_session, user_turns, last_titled, :turn) do
    (user_turns == 3 and last_titled < 3) or
      (user_turns >= 8 and user_turns - last_titled >= 5)
  end

  defp should_refresh_title?(_session, user_turns, last_titled, trigger)
       when trigger in [:preserve, :leave] do
    user_turns >= 2 and user_turns - last_titled >= 2
  end

  defp should_refresh_title?(_session, _user_turns, _last_titled, _trigger), do: false

  defp user_turn_count(messages) do
    Enum.count(messages, &(&1.role == "user" and is_binary(&1.content) and &1.content != ""))
  end

  defp apply_title(%{assigns: %{title_task: nil}} = socket, _result), do: socket

  defp apply_title(socket, {:ok, :keep}) do
    %{session_id: sid, turn_count: turn_count} = socket.assigns.title_task

    socket =
      if socket.assigns.session && socket.assigns.session.id == sid do
        assign(socket, :last_titled_turn_count, turn_count)
      else
        socket
      end

    assign(socket, :title_task, nil)
  end

  defp apply_title(socket, {:ok, title}) when is_binary(title) and title != "" do
    %{session_id: sid, turn_count: turn_count} = socket.assigns.title_task

    socket =
      case Sessions.get_session(sid, me_file(socket).id) do
        nil ->
          socket

        target_session ->
          title = if TagPolicy.mentioned_topic(title), do: "Qai chat", else: title
          {:ok, updated} = Sessions.set_title(target_session, title)

          socket =
            if socket.assigns.session && socket.assigns.session.id == sid do
              socket
              |> assign(:session, updated)
              |> assign(:last_titled_turn_count, turn_count)
            else
              socket
            end

          assign_sessions(socket)
      end

    assign(socket, :title_task, nil)
  end

  defp apply_title(socket, _error), do: assign(socket, :title_task, nil)

  ## Assigns

  defp me_file(socket), do: socket.assigns.current_scope.user.me_file

  defp assign_grant(socket) do
    grant =
      Qai.active_grant(socket.assigns.current_scope.true_user.id, me_file(socket).id)

    assign(socket, :grant, grant)
  end

  defp assign_sessions(socket) do
    me_file_id = me_file(socket).id

    socket
    |> assign(:sessions, Sessions.list_sessions(me_file_id))
    |> assign(:messages_session, Sessions.get_messages_session(me_file_id))
  end

  defp reload_messages(socket) do
    case socket.assigns.session do
      nil ->
        assign(socket, :messages, [])

      session ->
        socket
        |> assign(:session, TagPolicy.protect_title(session))
        |> assign(:messages, Sessions.list_messages(session.id))
    end
  end

  defp parse_category_ids(params) do
    params
    |> Map.get("category_ids", [])
    |> Enum.map(&String.to_integer/1)
  end

  defp error_message(:not_configured), do: "Qai is not configured on this server yet."

  defp error_message(:wall_clock_timeout),
    do: "That took too long to finish. Try sending your question again."

  defp error_message({:http, 429, _}), do: "Qai is busy right now. Try again in a moment."

  defp error_message({:api_error, %{"type" => "overloaded_error"}}),
    do: "Qai is busy right now. Try again in a moment."

  defp error_message(_), do: "Something went wrong mid-reply. The partial answer was kept."

  ## Rendering helpers

  # Hard breaks: replies often put each item on its own line with a single
  # newline ("🤙 **Austin local** — …"), which CommonMark would run together.
  # Bare internal Qadabra app URLs (common in the Messages thread where SMS
  # needs raw URLs) are masked into clean clickable labels for the in-app UI.
  defp markdown(content) do
    content
    |> mask_internal_app_urls()
    |> MDEx.to_html(
      extension: [strikethrough: true, table: true, autolink: true, tasklist: true],
      render: [hardbreaks: true]
    )
    |> case do
      {:ok, html} -> Phoenix.HTML.raw(html)
      {:error, _} -> content
    end
  end

  defp mask_internal_app_urls(content) when is_binary(content) do
    configured_host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")

    allowed_hosts =
      [configured_host, "qadabra.app", "www.qadabra.app"]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&String.downcase/1)
      |> Enum.uniq()

    # Match bare https?://... URLs not already inside markdown link targets ](...)
    Regex.replace(~r/(?<!\]\()https?:\/\/[^\s<>)\]]+/u, content, fn raw_url ->
      {clean_url, trailing} = split_trailing_url_punctuation(raw_url)

      case URI.parse(clean_url) do
        %URI{host: host, port: port, path: path, query: query} when is_binary(host) ->
          host_key =
            if is_integer(port) and port not in [80, 443],
              do: "#{String.downcase(host)}:#{port}",
              else: String.downcase(host)

          if host_key in allowed_hosts do
            relative = build_relative_path(path, query)
            label = label_for_internal_url(path, query)
            "[#{label}](#{relative})#{trailing}"
          else
            raw_url
          end

        _ ->
          raw_url
      end
    end)
  end

  defp mask_internal_app_urls(other), do: other

  defp split_trailing_url_punctuation(url) do
    case Regex.run(~r/^(.*?)([.,!?;:]+)$/u, url) do
      [_, base, punct] -> {base, punct}
      _ -> {url, ""}
    end
  end

  defp build_relative_path(path, query) do
    base = if is_binary(path) and path != "", do: path, else: "/"
    if is_binary(query) and query != "", do: "#{base}?#{query}", else: base
  end

  defp label_for_internal_url("/me_file_builder", query) do
    params = URI.decode_query(query || "")

    cond do
      is_binary(params["q"]) and params["q"] != "" ->
        "Open #{params["q"]} in MeFile Builder"

      is_binary(params["survey_id"]) and params["survey_id"] != "" ->
        "Open survey in MeFile Builder"

      is_binary(params["suggestion"]) and params["suggestion"] != "" ->
        "Review suggestion in MeFile Builder"

      true ->
        "Open in MeFile Builder"
    end
  end

  defp label_for_internal_url("/me_file", query) do
    case URI.decode_query(query || "")["status"] do
      "red" -> "Review red warnings in MeFile"
      "yellow" -> "Review MeFile warnings"
      _ -> "Open MeFile"
    end
  end

  defp label_for_internal_url("/go/trait/" <> _, _query), do: "Open in MeFile Builder"
  defp label_for_internal_url("/go/survey/" <> _, _query), do: "Open survey in MeFile Builder"
  defp label_for_internal_url("/go/warnings", _query), do: "Review red warnings in MeFile"
  defp label_for_internal_url("/go/review", _query), do: "Review MeFile warnings"
  defp label_for_internal_url("/go/ads", _query), do: "View Sponster ads"
  defp label_for_internal_url("/go/mefile", _query), do: "Open MeFile Builder"
  defp label_for_internal_url("/go/connectors", _query), do: "Connect an AI via MeCP"
  defp label_for_internal_url("/me_file/connectors", _query), do: "Connect an AI via MeCP"
  defp label_for_internal_url("/go/qai", _query), do: "Open Qai in Qadabra"
  defp label_for_internal_url("/ads", _query), do: "View Sponster ads"
  defp label_for_internal_url("/text/qai", _query), do: "Connect Qai Messages"
  defp label_for_internal_url(_path, _query), do: "Open in Qadabra"

  defp streaming_text(%{parts: parts, topics: topics}) do
    text = parts |> Enum.reverse() |> IO.iodata_to_binary()
    if TagPolicy.mentioned_topic(text, topics), do: "", else: text
  end

  defp session_label(%Session{title: title}) when is_binary(title) and title != "", do: title
  defp session_label(_), do: "New chat"

  # History rows: "Kept · Oct 3" (last activity) or "Fleeting · auto-fleets in 5 hrs",
  # the same wording as a tiqit's status line.
  defp session_meta(%Session{} = session, user) do
    if Session.preserved?(session),
      do: "Kept · #{day_label(session.updated_at, user)}",
      else: "Fleeting · auto-fleets in #{time_left(session.expires_at)}"
  end

  defp time_left(%DateTime{} = expires_at) do
    seconds = max(DateTime.diff(expires_at, DateTime.utc_now()), 0)

    if seconds >= 3600 do
      hours = div(seconds + 1800, 3600)
      "#{hours} #{if hours == 1, do: "hr", else: "hrs"}"
    else
      "#{max(div(seconds, 60), 1)} min"
    end
  end

  defp day_label(datetime, user) do
    date = datetime |> Qlarius.DateTime.to_user_timezone(user) |> DateTime.to_date()
    today = DateTime.utc_now() |> Qlarius.DateTime.to_user_timezone(user) |> DateTime.to_date()

    cond do
      date == today -> "Today"
      date == Date.add(today, -1) -> "Yesterday"
      date.year == today.year -> Calendar.strftime(date, "%b %-d")
      true -> Calendar.strftime(date, "%b %-d, %Y")
    end
  end

  defp last_assistant?(messages, message),
    do: message.role == "assistant" and List.last(messages).id == message.id

  @impl true
  def render(assigns) do
    ~H"""
    <div id="qai-pwa-detect" phx-hook="HiPagePWADetect">
      <Layouts.mobile
        {assigns}
        title="Qai"
        fixed_viewport={true}
        slide_over_active={@show_history}
        slide_over_title="Chats"
      >
        <div class="flex flex-col flex-1 min-h-0 mx-auto w-full max-w-2xl">
          <%= cond do %>
            <% !@configured -> %>
              <div class="qai-empty">
                <img src="/images/qai_logo_image.svg" alt="" class="qai-logo" />
                <p class="qai-empty__title">Qai isn't available yet</p>
                <p class="qai-empty__copy">Qai is not configured on this server yet.</p>
              </div>
            <% @grant == nil -> %>
              {render_optin(assigns)}
            <% true -> %>
              {render_chat(assigns)}
          <% end %>
        </div>

        <:slide_over_content>
          {render_history(assigns)}
        </:slide_over_content>
      </Layouts.mobile>
    </div>
    """
  end

  defp render_optin(assigns) do
    ~H"""
    <div class="qai-scroll">
      <form phx-submit="enable_qai" class="qai-optin">
        <div class="qai-optin__hero">
          <img src="/images/qai_logo_image.svg" alt="" class="qai-logo" />
          <h2 class="qai-optin__title">Meet Qai</h2>
          <p class="qai-optin__lead">Qai is your personal AI.</p>
        </div>

        <.surface_panel padding={false}>
          <ul class="qai-facts">
            <li class="qai-fact">
              <span class="qai-fact__icon"><.icon name="hero-eye-slash" class="size-5" /></span>
              <div>
                <p class="qai-fact__title">Private by design</p>
                <p class="qai-fact__copy">
                  Chats disappear after a day unless you keep them, and requests reach the
                  model anonymously.
                </p>
              </div>
            </li>
            <li class="qai-fact">
              <span class="qai-fact__icon">
                <.icon name="hero-identification" class="size-5" />
              </span>
              <div>
                <p class="qai-fact__title">Personal, through your MeFile</p>
                <p class="qai-fact__copy">
                  To personalize, Qai reads your MeFile through the same gated access any AI
                  connector gets.
                </p>
              </div>
            </li>
            <li class="qai-fact">
              <span class="qai-fact__icon">
                <.icon name="hero-shield-check" class="size-5" />
              </span>
              <div>
                <p class="qai-fact__title">Logged and revocable</p>
                <p class="qai-fact__copy">
                  Every read is logged, and you can revoke access any time from AI Connectors.
                </p>
              </div>
            </li>
          </ul>
        </.surface_panel>

        <section>
          <h3 class="detail-section-label">What Qai can see</h3>
          <.surface_panel>
            <p class="qai-optin__hint">
              Every category starts on. Open to turn any off. Very personal tags stay off.
            </p>
            <details class="qai-cats-accordion group">
              <summary class="qai-cats-accordion__toggle">
                Limit categories
                <.icon
                  name="hero-chevron-down-mini"
                  class="size-4 transition-transform group-open:rotate-180"
                />
              </summary>
              <div class="qai-cats">
                <label :for={cat <- @categories} class="qai-cat">
                  <input
                    type="checkbox"
                    name="category_ids[]"
                    value={cat.id}
                    checked
                    class="sr-only"
                  />
                  <.icon name="hero-check" class="qai-cat__check size-4" />
                  <.icon name="hero-minus" class="qai-cat__minus size-4" />
                  {cat.name}
                </label>
              </div>
            </details>
          </.surface_panel>
        </section>

        <button type="submit" class="btn btn-primary rounded-full qai-optin__cta">
          Enable Qai
        </button>
      </form>
    </div>
    """
  end

  defp render_chat(assigns) do
    ~H"""
    <div id="qai-chat" class="flex flex-col flex-1 min-h-0" phx-hook="QaiKeyboard">
      <%!-- Session bar: like the slide-over header, round chips either side of the title --%>
      <div class="qai-bar">
        <button
          type="button"
          class="qai-bar__btn"
          phx-click="toggle_history"
          aria-label="Chats"
          title="Chats"
        >
          <.icon name="hero-chat-bubble-left-right" class="size-5" />
        </button>
        <div class="qai-bar__center">
          <p class="qai-bar__title">{if @session, do: session_label(@session), else: "New chat"}</p>
          <%= cond do %>
            <% @session && Session.messages_channel?(@session) -> %>
              <.link
                navigate={~p"/settings?setting=qai"}
                class="qai-keep"
                title={"Messages thread auto-fleets turns older than #{Sessions.messages_retention_days(@current_scope.user.me_file)} days. Tap to adjust in Settings."}
              >
                <.icon name="hero-device-phone-mobile" class="size-3.5" />
                Messages · {Sessions.messages_retention_days(@current_scope.user.me_file)}d fleeting
              </.link>
            <% @session != nil -> %>
              <button
                type="button"
                phx-click="toggle_preserve"
                class={["qai-keep", Session.preserved?(@session) && "is-kept"]}
                title={
                  if Session.preserved?(@session),
                    do: "Kept until you delete it. Tap to make it fleeting.",
                    else:
                      "Auto-fleets #{Sessions.fleeting_hours(@current_scope.user.me_file)} hours after your last message. Tap to keep it."
                }
              >
                <.icon
                  name={if Session.preserved?(@session), do: "hero-lock-closed", else: "hero-clock"}
                  class="size-3.5"
                />
                {if Session.preserved?(@session), do: "Kept", else: "Fleeting"}
              </button>
            <% true -> %>
              <span class="qai-keep is-static">
                <.icon name="hero-clock" class="size-3.5" />
                Fleeting ({Sessions.fleeting_hours(@current_scope.user.me_file)}h)
              </span>
          <% end %>
        </div>
        <button
          type="button"
          class="qai-bar__btn"
          phx-click="new_chat"
          disabled={@session == nil and @stream == nil}
          aria-label="New chat"
          title="New chat"
        >
          <.icon name="hero-pencil-square" class="size-5" />
        </button>
      </div>

      <%!-- Messages --%>
      <div id="qai-messages" class="qai-thread" phx-hook="QaiScroll">
        <div
          :if={!Connection.active?(@qai_connection) && Messaging.configured?()}
          id="qai-connect-messaging-banner"
          class="mx-auto mb-3 flex w-full max-w-2xl items-center justify-between gap-3 rounded-2xl border border-primary/20 bg-primary/5 px-4 py-3 text-left"
        >
          <div class="flex items-center gap-3 min-w-0">
            <img
              src="/images/qai_avatar.png"
              alt="Qai"
              class="h-9 w-9 shrink-0 rounded-xl object-cover"
            />
            <div class="min-w-0">
              <p class="text-sm font-semibold text-base-content">Text Qai in Messages</p>
              <p class="text-xs text-base-content/70">
                Get Sponster ad alerts and concierge help right in Apple Messages or SMS.
              </p>
            </div>
          </div>
          <.link
            navigate={~p"/text/qai"}
            class="btn btn-primary btn-sm shrink-0 rounded-full text-xs"
          >
            Connect
          </.link>
        </div>

        <div :if={@messages == [] && @stream == nil} class="qai-empty">
          <img src="/images/qai_logo_image.svg" alt="" class="qai-logo" />
          <p class="qai-empty__title">
            <%= if @session && Session.messages_channel?(@session) do %>
              Qai Messages thread
            <% else %>
              Private, fleeting, yours.
            <% end %>
          </p>
          <p class="qai-empty__copy">
            <%= if @session && Session.messages_channel?(@session) do %>
              Your text conversations with Qai live here. Messages auto-fleet after{" "}
              {Sessions.messages_retention_days(@current_scope.user.me_file)} days.
            <% else %>
              Ask anything. Chats auto-fleet {Sessions.fleeting_hours(@current_scope.user.me_file)} hours
              after your last message unless you keep them.
            <% end %>
          </p>
          <p :if={@degraded} class="qai-empty__note">
            <.icon name="hero-exclamation-triangle" class="size-4 shrink-0" />
            Heads up: your MeFile capsule could not be loaded, so this chat is unpersonalized.
          </p>
        </div>

        <%= for message <- @messages, message.content != "" or message.stopped do %>
          <div :if={message.role == "user"} class="qai-msg qai-msg--user">
            <div class="qai-bubble">{message.content}</div>
          </div>
          <div :if={message.role == "assistant"} class="qai-msg qai-msg--assistant">
            <span class="qai-mark"><.icon name="hero-sparkles" class="size-4" /></span>
            <div class="qai-msg__body">
              <div class="qai-md">{markdown(message.content)}</div>
              <p :if={message.stopped} class="qai-msg__stopped">
                <.icon name="hero-stop-circle" class="size-3.5" /> Stopped
              </p>
              <div
                :if={@stream == nil && last_assistant?(@messages, message)}
                class="qai-msg__actions"
              >
                <textarea id={"qai-msg-raw-#{message.id}"} class="hidden" readonly>{message.content}</textarea>
                <button
                  id={"qai-copy-#{message.id}"}
                  type="button"
                  class="qai-action"
                  phx-hook="CopyToClipboard"
                  data-target={"qai-msg-raw-#{message.id}"}
                  data-copied-label="Copied"
                >
                  <.icon name="hero-clipboard-document" class="size-4" />
                  <span data-copy-label>Copy</span>
                </button>
                <button type="button" class="qai-action" phx-click="regenerate">
                  <.icon name="hero-arrow-path" class="size-4" /> Regenerate
                </button>
              </div>
            </div>
          </div>
        <% end %>

        <div :if={@stream} class="qai-msg qai-msg--assistant">
          <span class="qai-mark"><.icon name="hero-sparkles" class="size-4" /></span>
          <div class="qai-msg__body">
            <%= if streaming_text(@stream) == "" do %>
              <span class="qai-typing" aria-label="Qai is replying"><i></i><i></i><i></i></span>
            <% else %>
              <div class="qai-md">{markdown(streaming_text(@stream))}</div>
            <% end %>
          </div>
        </div>
      </div>

      <%!-- Composer: one capsule; send becomes Stop while a reply streams --%>
      <div class="qai-composer-area">
        <p :if={@composer_error} class="qai-composer-error">
          <.icon name="hero-exclamation-circle" class="size-4 shrink-0" /> {@composer_error}
        </p>
        <form
          id="qai-composer"
          phx-submit="send"
          phx-hook="QaiComposer"
          class="qai-composer"
          data-streaming={to_string(@stream != nil)}
        >
          <div id="qai-composer-field" class="qai-composer__field" phx-update="ignore">
            <textarea
              id="qai-composer-input"
              name="message"
              rows="1"
              placeholder="Message Qai"
              aria-label="Message Qai"
              autocomplete="off"
              enterkeyhint="send"
              class="qai-composer__input"
            ></textarea>
          </div>
          <button :if={@stream == nil} type="submit" class="qai-composer__send" aria-label="Send">
            <.icon name="hero-arrow-up" class="size-5" />
          </button>
          <button
            :if={@stream}
            type="button"
            class="qai-composer__send is-stop"
            phx-click="stop"
            aria-label="Stop"
            title="Stop"
          >
            <.icon name="hero-stop-solid" class="size-4" />
          </button>
        </form>
      </div>
    </div>
    """
  end

  # Chat list for the slide-over: pinned Messages thread on top, then web multi-chats.
  defp render_history(assigns) do
    ~H"""
    <div class="qai-history">
      <button type="button" class="qai-history__new" phx-click="new_chat">
        <.icon name="hero-pencil-square" class="size-4" /> New chat
      </button>

      <div class="mb-3">
        <p class="px-1 pb-1.5 text-xs font-semibold uppercase tracking-wide text-base-content/50">
          Messages thread
        </p>
        <%= if Connection.active?(@qai_connection) || @messages_session do %>
          <ul class="surface-panel qai-history__list">
            <li class={[
              "qai-history__item",
              @session && Session.messages_channel?(@session) && "is-current"
            ]}>
              <button
                type="button"
                class="qai-history__open"
                phx-click="open_messages_thread"
              >
                <span class="qai-history__icon">
                  <.icon name="hero-device-phone-mobile" class="size-[18px] text-primary" />
                </span>
                <span class="qai-history__main">
                  <span class="qai-history__title flex items-center gap-1.5">
                    Qai Messages
                    <span
                      :if={Connection.active?(@qai_connection)}
                      class="badge badge-success badge-xs"
                    >
                      Connected
                    </span>
                  </span>
                  <span class="qai-history__meta">
                    Extended fleeting · {Sessions.messages_retention_days(@current_scope.user.me_file)} days
                  </span>
                </span>
              </button>
            </li>
          </ul>
        <% else %>
          <.link
            :if={Messaging.configured?()}
            navigate={~p"/text/qai"}
            class="surface-panel flex items-center gap-3 rounded-2xl p-3 text-left transition hover:bg-base-200/70"
          >
            <img
              src="/images/qai_avatar.png"
              alt="Qai"
              class="h-9 w-9 shrink-0 rounded-xl object-cover"
            />
            <span class="flex-1 min-w-0">
              <span class="block text-sm font-semibold text-base-content">
                Connect Qai in Messages
              </span>
              <span class="block text-xs text-base-content/60">
                Text Qai directly & get Sponster alerts
              </span>
            </span>
            <.icon name="hero-chevron-right" class="size-4 text-base-content/40" />
          </.link>
        <% end %>
      </div>

      <p class="px-1 pb-1.5 text-xs font-semibold uppercase tracking-wide text-base-content/50">
        In-app chats
      </p>

      <p :if={@sessions == []} class="qai-history__empty">
        No chats yet. Fleeting chats auto-fleet {Sessions.fleeting_hours(@current_scope.user.me_file)} hours after your last message.
      </p>

      <ul :if={@sessions != []} class="surface-panel qai-history__list">
        <li
          :for={session <- @sessions}
          class={["qai-history__item", @session && @session.id == session.id && "is-current"]}
        >
          <button
            type="button"
            class="qai-history__open"
            phx-click="open_session"
            phx-value-id={session.id}
          >
            <span class={["qai-history__icon", Session.preserved?(session) && "is-kept"]}>
              <.icon
                name={
                  if Session.preserved?(session),
                    do: "hero-lock-closed",
                    else: "hero-chat-bubble-left"
                }
                class="size-[18px]"
              />
            </span>
            <span class="qai-history__main">
              <span class="qai-history__title">{session_label(session)}</span>
              <span class="qai-history__meta">
                {session_meta(session, @current_scope.user)}
              </span>
            </span>
          </button>
          <button
            type="button"
            class="qai-history__delete"
            phx-click="delete_session"
            phx-value-id={session.id}
            data-confirm="Delete this chat permanently?"
            aria-label="Delete chat"
            title="Delete chat"
          >
            <.icon name="hero-trash" class="size-4" />
          </button>
        </li>
      </ul>
    </div>
    """
  end
end
