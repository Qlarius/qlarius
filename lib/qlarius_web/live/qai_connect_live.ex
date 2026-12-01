defmodule QlariusWeb.QaiConnectLive do
  use QlariusWeb, :live_view

  import QlariusWeb.Components.QaiConnectCard

  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection

  on_mount {QlariusWeb.DetectMobile, :detect_mobile}

  @impl true
  def mount(params, _session, socket) do
    me_file = current_me_file(socket)
    welcome? = Map.get(params, "welcome") in ["1", "true"]
    connected = Messaging.connected?(me_file)

    if connected?(socket) and me_file do
      Messaging.subscribe_me_file(me_file.id)
    end

    {:ok,
     socket
     |> assign(:page_title, "Text Qai")
     |> assign(:welcome?, welcome?)
     |> assign(:connected, connected)
     |> assign(:signed_in?, not is_nil(me_file))}
  end

  @impl true
  def handle_info({:qai_connection_updated, %Connection{} = conn}, socket) do
    {:noreply, assign(socket, :connected, Connection.active?(conn))}
  end

  @impl true
  def handle_event("referral_code_from_storage", _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <main class="min-h-screen flex flex-col items-center justify-center bg-base-200 dark:bg-base-300 px-4 py-10">
      <div class="w-full max-w-md rounded-3xl bg-base-100 p-7 sm:p-9 shadow-xl ring-1 ring-base-content/10">
        <.qai_connect_card
          id="standalone-qai-connect"
          connected={@connected}
          welcome={@welcome?}
          continue_href={if(@signed_in?, do: ~p"/home", else: ~p"/connect")}
          continue_label={if(@signed_in?, do: "Continue to Qadabra", else: "Sign in to Qadabra")}
          skip_href={if(@signed_in?, do: ~p"/home", else: nil)}
          skip_label={if(@welcome?, do: "Skip for now", else: "Back to Qadabra")}
        />

        <div class="mt-6 border-t border-base-content/10 pt-4 text-center">
          <.link
            navigate={if(@signed_in?, do: ~p"/home", else: ~p"/")}
            class="text-xs font-medium text-base-content/50 underline underline-offset-4 hover:text-base-content"
          >
            qadabra.app
          </.link>
        </div>
      </div>
    </main>
    """
  end

  defp current_me_file(socket) do
    case socket.assigns[:current_scope] do
      %{user: %{me_file: %{id: _} = me_file}} -> me_file
      _ -> nil
    end
  end
end
