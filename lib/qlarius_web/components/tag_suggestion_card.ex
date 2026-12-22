defmodule QlariusWeb.Components.TagSuggestionCard do
  @moduledoc """
  One suggested tag on Home or an empty Ads page. The host handles
  `tag_suggestion_later`. Renders nothing without a suggestion.
  """

  use Phoenix.Component

  attr :id, :string, required: true
  attr :suggestion, :map, default: nil

  def tag_suggestion_card(assigns) do
    ~H"""
    <section
      :if={@suggestion}
      id={@id}
      class="surface-panel flex flex-col gap-3 p-4"
      aria-labelledby={"#{@id}-title"}
    >
      <div>
        <p class="text-sm text-base-content/60">{@suggestion.category}</p>
        <h2 id={"#{@id}-title"} class="text-lg font-semibold text-base-content">
          {@suggestion.prompt}
        </h2>
      </div>
      <div class="flex flex-wrap gap-2">
        <.link navigate={@suggestion.url} class="btn btn-primary btn-sm rounded-full">
          Add a tag
        </.link>
        <button
          type="button"
          class="btn btn-ghost btn-sm rounded-full"
          phx-click="tag_suggestion_later"
        >
          Maybe later
        </button>
      </div>
    </section>
    """
  end
end
