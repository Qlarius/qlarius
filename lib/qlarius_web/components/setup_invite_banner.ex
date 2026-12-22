defmodule QlariusWeb.Components.SetupInviteBanner do
  @moduledoc false
  use Phoenix.Component

  attr :id, :string, required: true
  attr :compact, :boolean, default: false

  def banner(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "rounded-2xl border border-primary/20 bg-primary/5 text-left",
        if(@compact, do: "p-3", else: "p-4")
      ]}
    >
      <div class="flex items-start justify-between gap-3">
        <div class="min-w-0 space-y-1">
          <p class={[
            "font-semibold text-base-content",
            if(@compact, do: "text-sm", else: "text-base")
          ]}>
            Build your MeFile, one tag at a time
          </p>
          <p class={["text-base-content/70", if(@compact, do: "text-xs", else: "text-sm")]}>
            Start with your Essentials when you have a moment. This page stays right here.
          </p>
        </div>
        <button
          type="button"
          phx-click="dismiss_setup_invite"
          class="btn btn-ghost btn-xs rounded-full text-base-content/50"
          aria-label="Dismiss setup invite"
        >
          <span aria-hidden="true">&times;</span>
        </button>
      </div>
      <div class={["flex flex-wrap gap-2", if(@compact, do: "mt-2", else: "mt-3")]}>
        <.link
          navigate="/me_file_builder"
          class={["btn btn-primary rounded-full", if(@compact, do: "btn-xs", else: "btn-sm")]}
        >
          Add tags
        </.link>
        <button
          type="button"
          phx-click="setup_invite_later"
          class={["btn btn-ghost rounded-full", if(@compact, do: "btn-xs", else: "btn-sm")]}
        >
          Later
        </button>
      </div>
    </div>
    """
  end
end
