defmodule QlariusWeb.Dev.QaiMessagesSimulatorLive do
  @moduledoc """
  Dev-only local iMessage/SMS simulator for testing the Qai Messages concierge
  end-to-end ("Yo Qai!" handshake, Qai.vcf card, STOP/PAUSE/FORGET, 2-way Qai
  replies, and Sponster alerts) using `Qlarius.Qai.Messaging.Adapters.Local`.
  """

  use QlariusWeb, :live_view

  import Ecto.Query

  alias Qlarius.Accounts.User
  alias Qlarius.Jobs.{ProcessQaiInboundMessageWorker, SendHourlyQaiAdAlertsWorker}
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Adapters.Local
  alias Qlarius.Repo

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Qlarius.PubSub, Local.topic())
    end

    users = load_users()

    first_phone =
      users |> List.first() |> then(&(&1 && &1.mobile_number_encrypted)) || "+15551234567"

    {:ok,
     socket
     |> assign(:page_title, "Qai Messages Simulator (Dev)")
     |> assign(:users, users)
     |> assign(:phone_number, first_phone)
     |> assign(:draft, "Yo Qai!")
     |> assign(:messages, Local.list_messages(first_phone))
     |> assign(:connection, connection_for_phone(first_phone))}
  end

  @impl true
  def handle_event("select_phone", %{"phone" => phone}, socket) do
    {:noreply,
     socket
     |> assign(:phone_number, phone)
     |> assign(:messages, Local.list_messages(phone))
     |> assign(:connection, connection_for_phone(phone))}
  end

  def handle_event("send_inbound", %{"phone" => phone, "content" => content}, socket) do
    phone = String.trim(phone)
    content = String.trim(content)

    if phone != "" and content != "" do
      job = %Oban.Job{
        args: %{
          "external_id" => "sim_in_#{System.unique_integer([:positive, :monotonic])}",
          "from_number" => phone,
          "to_number" => Messaging.phone_number(),
          "content" => content,
          "provider" => "local"
        }
      }

      _ = ProcessQaiInboundMessageWorker.perform(job)
    end

    {:noreply,
     socket
     |> assign(:phone_number, phone)
     |> assign(:draft, "")
     |> assign(:messages, Local.list_messages(phone))
     |> assign(:connection, connection_for_phone(phone))}
  end

  def handle_event("quick_command", %{"cmd" => cmd}, socket) do
    handle_event(
      "send_inbound",
      %{"phone" => socket.assigns.phone_number, "content" => cmd},
      socket
    )
  end

  def handle_event("trigger_hourly_alerts", _params, socket) do
    _ = SendHourlyQaiAdAlertsWorker.perform(%Oban.Job{args: %{}})

    {:noreply,
     socket
     |> assign(:messages, Local.list_messages(socket.assigns.phone_number))
     |> assign(:connection, connection_for_phone(socket.assigns.phone_number))
     |> put_flash(:info, "Ran SendHourlyQaiAdAlertsWorker")}
  end

  def handle_event("clear_feed", _params, socket) do
    Local.clear()
    {:noreply, assign(socket, :messages, [])}
  end

  @impl true
  def handle_info({:qai_local_message, _record}, socket) do
    phone = socket.assigns.phone_number

    {:noreply,
     socket
     |> assign(:messages, Local.list_messages(phone))
     |> assign(:connection, connection_for_phone(phone))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main class="min-h-screen bg-base-200 p-6">
      <div class="mx-auto max-w-3xl space-y-6">
        <div class="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 class="text-2xl font-bold text-base-content">Qai Messages Simulator</h1>
            <p class="text-sm text-base-content/70">
              Simulate inbound Apple Messages / SMS texts against Qai ({Messaging.formatted_phone_number()})
            </p>
          </div>
          <div class="flex gap-2">
            <button
              type="button"
              phx-click="trigger_hourly_alerts"
              class="btn btn-outline btn-sm rounded-full"
            >
              Run Hourly Alerts
            </button>
            <button
              type="button"
              phx-click="clear_feed"
              class="btn btn-ghost btn-sm rounded-full"
            >
              Clear Log
            </button>
          </div>
        </div>

        <div class="rounded-2xl bg-base-100 p-5 shadow-sm ring-1 ring-base-content/10 space-y-4">
          <div class="flex flex-wrap items-center gap-2">
            <span class="text-xs font-semibold uppercase text-base-content/50">Test User:</span>
            <button
              :for={user <- @users}
              type="button"
              phx-click="select_phone"
              phx-value-phone={user.mobile_number_encrypted}
              class={[
                "btn btn-xs rounded-full",
                if(@phone_number == user.mobile_number_encrypted,
                  do: "btn-primary",
                  else: "btn-outline"
                )
              ]}
            >
              {user.alias} ({user.mobile_number_encrypted})
            </button>
          </div>

          <div
            :if={@connection}
            class="flex flex-wrap items-center gap-3 text-xs text-base-content/70"
          >
            <span class="badge badge-sm badge-soft">Status: {@connection.status}</span>
            <span>Unanswered alerts: {@connection.consecutive_unanswered_alerts}</span>
            <span :if={@connection.vcard_sent_at}>vCard sent</span>
            <span :if={@connection.pending_tag_proposal} class="badge badge-warning badge-sm">
              Pending tag: {@connection.pending_tag_proposal["trait_name"]}
            </span>
          </div>

          <div class="flex flex-wrap gap-1.5">
            <button
              :for={cmd <- ["Yo Qai!", "PAUSE", "START", "FORGET", "STOP"]}
              type="button"
              phx-click="quick_command"
              phx-value-cmd={cmd}
              class="btn btn-xs btn-ghost rounded-full border border-base-content/15"
            >
              {cmd}
            </button>
          </div>

          <form phx-submit="send_inbound" class="flex flex-col gap-2 sm:flex-row">
            <input
              type="text"
              name="phone"
              value={@phone_number}
              placeholder="+15551234567"
              class="input input-bordered sm:w-44"
            />
            <input
              type="text"
              name="content"
              value={@draft}
              placeholder="Type a simulated text to Qai..."
              class="input input-bordered flex-1"
            />
            <button type="submit" class="btn btn-primary rounded-full">
              Send as User
            </button>
          </form>
        </div>

        <div class="rounded-2xl bg-base-100 p-5 shadow-sm ring-1 ring-base-content/10 space-y-3">
          <h2 class="text-sm font-semibold uppercase tracking-wide text-base-content/50">
            Outbound Local Adapter Feed
          </h2>

          <p :if={@messages == []} class="text-sm text-base-content/50">
            No outbound Qai messages recorded for {@phone_number} yet. Send "Yo Qai!" above to trigger the handshake and vCard.
          </p>

          <div
            :for={msg <- @messages}
            class="rounded-2xl bg-base-200/70 p-4 space-y-1.5 text-sm text-base-content"
          >
            <div class="flex items-center justify-between text-xs text-base-content/55">
              <span class="font-semibold">
                {if msg.kind == :vcard, do: "Qai Contact Card (.vcf)", else: "Qai"}
              </span>
              <span>{Calendar.strftime(msg.sent_at, "%H:%M:%S UTC")}</span>
            </div>
            <p :if={msg.content != ""} class="whitespace-pre-wrap">{msg.content}</p>
            <a
              :if={msg.media_url}
              href="/qai/contact.vcf"
              target="_blank"
              class="inline-flex items-center gap-1.5 rounded-xl bg-base-100 px-3 py-2 text-xs font-semibold text-primary ring-1 ring-base-content/10"
            >
              Qai.vcf ({msg.media_url})
            </a>
          </div>
        </div>
      </div>
    </main>
    """
  end

  defp load_users do
    from(u in User,
      where: not is_nil(u.mobile_number_hash),
      order_by: [desc: u.id],
      limit: 8
    )
    |> Repo.all()
  end

  defp connection_for_phone(phone) do
    case Messaging.resolve_active_target_for_phone(phone) do
      {:ok, %{me_file: me_file}} -> Messaging.get_connection_by_me_file(me_file.id)
      :not_found -> nil
    end
  end
end
