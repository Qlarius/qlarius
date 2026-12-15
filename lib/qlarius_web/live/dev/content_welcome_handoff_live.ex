defmodule QlariusWeb.Dev.ContentWelcomeHandoffLive do
  @moduledoc """
  Disposable, local-only fixture for verifying content-welcome handoff opens.

  Mounts the real `AuthSheet` already on the embedded content welcome (dev
  routes only) so AuthFinalize's unmodified `window.open` runs after a native
  button click. No signup, OTP, live sends, or session overrides.
  """

  use QlariusWeb, :live_view

  alias Qlarius.Onboarding.ContentWelcome

  @fixture_origin "http://127.0.0.1:8765/publisher.html"

  @impl true
  def mount(_params, _session, socket) do
    origin = ContentWelcome.sanitize_origin_url(@fixture_origin)

    {:ok,
     socket
     |> assign(:page_title, "Content welcome handoff fixture (dev)")
     |> assign(:fixture_origin, origin)
     |> assign(:show_auth_sheet, true)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen bg-base-200 px-4 py-10">
      <div class="mx-auto w-full max-w-lg space-y-4">
        <div
          class="rounded-2xl border border-warning/40 bg-warning/10 p-3 text-xs text-base-content/80"
          data-testid="content-welcome-fixture-banner"
        >
          Dev-only AuthSheet content-welcome fixture. Publisher origin:
          <span data-testid="fixture-origin">{@fixture_origin}</span>
        </div>

        <.live_component
          module={QlariusWeb.Components.AuthSheet}
          id="content-welcome-handoff-fixture"
          show={@show_auth_sheet}
          surface={:on_widget_standalone}
          intro_context={:publisher}
          referral_context={nil}
          signup_intent={nil}
          content_origin_url={@fixture_origin}
          content_return_to={nil}
          client_ip="127.0.0.1"
          user_agent="content-welcome-handoff-fixture"
          connect_brand={:qadabra}
          popup={false}
          fixture_content_welcome={true}
          fixture_alias="FixtureUser"
          on_cancel={JS.push("noop")}
          backdrop_class="bg-transparent"
          overlay_z_class="relative z-10"
          panel_border_class="border border-base-300 shadow-sm"
        />
      </div>
    </div>
    """
  end

  @impl true
  def handle_event("noop", _params, socket), do: {:noreply, socket}
end
