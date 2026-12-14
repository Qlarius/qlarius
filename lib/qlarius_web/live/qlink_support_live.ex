defmodule QlariusWeb.QlinkSupportLive do
  use QlariusWeb, :live_view

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Support a creator")
     |> assign(:current_path, "/qlink/support")}
  end

  def render(assigns) do
    ~H"""
    <div class="page-canvas mx-auto max-w-lg px-4 py-10">
      <.surface_panel>
        <h1 class="text-xl font-bold text-base-content">Support a creator</h1>
        <p class="mt-2 text-sm text-base-content/70">
          This link does not choose a recipient. Open the creator's Qlink page, pick the tip there, and confirm it yourself. Nothing is sent from this page.
        </p>
      </.surface_panel>
    </div>
    """
  end
end
