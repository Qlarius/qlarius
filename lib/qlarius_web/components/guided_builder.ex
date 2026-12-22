defmodule QlariusWeb.Components.GuidedBuilder do
  @moduledoc """
  The guided side of MeFile Builder: one spotlight tag and up to three more.
  Styles are the `.guided-*` rules in app.css. Every card is complete as text;
  category artwork is added when there is some.
  """
  use Phoenix.Component

  use Phoenix.VerifiedRoutes,
    endpoint: QlariusWeb.Endpoint,
    router: QlariusWeb.Router,
    statics: QlariusWeb.static_paths()

  import QlariusWeb.CoreComponents
  import QlariusWeb.SensitivityComponents, only: [sensitivity_level: 1]

  alias Qlarius.YouData.TagRecommendations.Deck

  @sensitive_description "Add it only if it's worth it to you. You can remove it anytime."
  @default_description "Tags you add can help pull more relevant sponsors for you."

  attr :active, :atom, required: true

  def builder_view_switch(assigns) do
    ~H"""
    <.pill_join_selector id="builder-view-switch" label="Builder view" class="mb-5">
      <.pill_join_item
        :for={{view, label} <- [builder: "Guided", index: "Index"]}
        active={@active == view}
        phx-click="set_builder_view"
        phx-value-mode={view}
        aria-pressed={to_string(@active == view)}
      >
        {label}
      </.pill_join_item>
    </.pill_join_selector>
    """
  end

  attr :guided, :map, required: true
  attr :review_count, :integer, default: 0

  def guided_builder(assigns) do
    ~H"""
    <section id="guided-builder" class="guided-builder" aria-label="Suggested tags">
      <button
        :if={@review_count > 0}
        id="guided-qai-review"
        type="button"
        class="guided-review"
        phx-click="set_builder_view"
        phx-value-mode="index"
      >
        <span>
          {if @review_count == 1,
            do: "Qai has 1 tag for you to review",
            else: "Qai has #{@review_count} tags for you to review"}
        </span>
        <.icon name="hero-chevron-right" class="h-4 w-4 shrink-0" />
      </button>

      <%= cond do %>
        <% @guided.status == :loading -> %>
          <.guided_skeleton />
        <% @guided.status == :failed -> %>
          <.guided_message
            title="Couldn't load your suggestions"
            text="You can still find any tag in the Index."
          >
            <button type="button" class="btn btn-primary rounded-full" phx-click="guided_reload">
              Try again
            </button>
            <.index_button />
          </.guided_message>
        <% @guided.finished? -> %>
          <.guided_message
            title="You're all set for today"
            text="Your tags are saved to your MeFile. Come back whenever you like."
          >
            <.link navigate={~p"/home"} class="btn btn-primary rounded-full">Go to Home</.link>
            <button type="button" class="btn btn-ghost rounded-full" phx-click="guided_keep_going">
              Keep tagging
            </button>
          </.guided_message>
        <% @guided.deck.cards == [] -> %>
          <.guided_message
            title="Nothing new to suggest right now"
            text="You can add or edit any tag in the Index."
          >
            <.index_button primary />
            <.link navigate={~p"/home"} class="btn btn-ghost rounded-full">Go to Home</.link>
          </.guided_message>
        <% true -> %>
          <.guided_note guided={@guided} />
          <div class="guided-cards">
            <.spotlight card={hd(@guided.deck.cards)} art={@guided.art} />
            <ul :if={tl(@guided.deck.cards) != []} class="guided-mix" aria-label="More tags to add">
              <.mix_card :for={card <- tl(@guided.deck.cards)} card={card} art={@guided.art} />
            </ul>
          </div>
          <div class="guided-foot">
            <button
              id="guided-shuffle"
              type="button"
              class="btn btn-ghost rounded-full"
              phx-click="guided_shuffle"
            >
              <.icon name="hero-arrow-path" class="h-4 w-4" /> Shuffle
            </button>
            <button
              id="guided-done"
              type="button"
              class="btn btn-ghost rounded-full"
              phx-click="guided_done"
            >
              Done for now
            </button>
          </div>
      <% end %>

      <details :if={@guided.hidden != []} id="guided-hidden" class="guided-hidden">
        <summary>Not interested ({length(@guided.hidden)})</summary>
        <ul>
          <li :for={trait <- @guided.hidden}>
            <span>{trait.name}</span>
            <button
              type="button"
              class="guided-quiet"
              phx-click="guided_restore"
              phx-value-id={trait.id}
              aria-label={"Suggest #{trait.name} again"}
            >
              Suggest again
            </button>
          </li>
        </ul>
      </details>
    </section>
    """
  end

  attr :guided, :map, required: true

  defp guided_note(assigns) do
    ~H"""
    <div :if={@guided.stop?} id="guided-stop" class="guided-note">
      <p id="guided-stop-title" class="guided-note__text" tabindex="-1">
        Nice set of tags. This is a good place to stop, or keep going if you like.
      </p>
      <div class="guided-note__actions">
        <button type="button" class="btn btn-primary btn-sm rounded-full" phx-click="guided_done">
          Done for now
        </button>
        <button type="button" class="btn btn-ghost btn-sm rounded-full" phx-click="guided_next">
          Keep tagging
        </button>
      </div>
    </div>
    <div :if={!@guided.stop? && Deck.any_saved?(@guided.deck)} id="guided-next" class="guided-note">
      <p class="guided-note__text">Want to tag something else?</p>
      <div class="guided-note__actions">
        <button
          id="guided-next-button"
          type="button"
          class="btn btn-primary btn-sm rounded-full"
          phx-click="guided_next"
        >
          Show another
        </button>
      </div>
    </div>
    """
  end

  attr :card, :map, required: true
  attr :art, :map, required: true

  defp spotlight(assigns) do
    ~H"""
    <article
      id={"guided-card-#{@card.id}"}
      class={["guided-spotlight", @card.tags != [] && "guided-card--saved"]}
      aria-labelledby={"guided-title-#{@card.id}"}
    >
      <div class="guided-spotlight__head">
        <.category_art art={@art[@card.category_id]} class="guided-art guided-art--large" />
        <p class="guided-eyebrow">
          <span :if={@card.category}>{@card.category}</span>
          <.sensitivity_level :if={@card.sensitivity > 0} score={@card.sensitivity} />
          <span :if={@card.reason} class="guided-reason">{@card.reason}</span>
        </p>
      </div>
      <h2 id={"guided-title-#{@card.id}"} class="guided-spotlight__title">{@card.prompt}</h2>
      <%= if @card.tags == [] do %>
        <p class="guided-spotlight__text">
          {@card.description || default_description(@card.sensitivity)}
        </p>
        <div class="guided-spotlight__actions">
          <button
            id={"guided-open-#{@card.id}"}
            type="button"
            class="btn btn-primary rounded-full"
            phx-click="guided_open"
            phx-value-id={@card.id}
          >
            Add tag
          </button>
          <button
            type="button"
            class="guided-quiet"
            phx-click="guided_later"
            phx-value-id={@card.id}
          >
            Maybe later
          </button>
          <button
            type="button"
            class="guided-quiet"
            phx-click="guided_not_interested"
            phx-value-id={@card.id}
          >
            Not interested
          </button>
        </div>
      <% else %>
        <.saved_tags card={@card} />
      <% end %>
    </article>
    """
  end

  attr :card, :map, required: true
  attr :art, :map, required: true

  defp mix_card(assigns) do
    ~H"""
    <li
      id={"guided-card-#{@card.id}"}
      class={["guided-mix__card", @card.tags != [] && "guided-card--saved"]}
    >
      <%= if @card.tags == [] do %>
        <button
          id={"guided-open-#{@card.id}"}
          type="button"
          class="guided-mix__open"
          phx-click="guided_open"
          phx-value-id={@card.id}
        >
          <.category_art art={@art[@card.category_id]} class="guided-art" />
          <span class="guided-mix__copy">
            <span class="guided-eyebrow">
              <span :if={@card.category}>{@card.category}</span>
              <.sensitivity_level :if={@card.sensitivity > 0} score={@card.sensitivity} />
            </span>
            <span class="guided-mix__title">{@card.prompt}</span>
          </span>
        </button>
        <button
          type="button"
          class="guided-mix__later"
          phx-click="guided_later"
          phx-value-id={@card.id}
          aria-label={"Maybe later: #{@card.prompt}"}
          title="Maybe later"
        >
          <.icon name="hero-x-mark-micro" class="h-4 w-4" />
        </button>
      <% else %>
        <div class="guided-mix__done">
          <span class="guided-mix__title">{@card.prompt}</span>
          <.saved_tags card={@card} />
        </div>
      <% end %>
    </li>
    """
  end

  attr :card, :map, required: true

  defp saved_tags(assigns) do
    ~H"""
    <div class="guided-saved">
      <.icon name="hero-check-circle-solid" class="guided-saved__check" />
      <ul class="guided-saved__tags" aria-label="Values saved">
        <li :for={tag <- @card.tags}>{tag}</li>
      </ul>
      <button
        id={"guided-open-#{@card.id}"}
        type="button"
        class="guided-quiet"
        phx-click="guided_open"
        phx-value-id={@card.id}
        aria-label={"Edit tag: #{@card.name}"}
      >
        Edit tag
      </button>
    </div>
    """
  end

  attr :art, :map, default: nil
  attr :class, :string, required: true

  @doc "A category's artwork for the current theme. One theme on its own serves both."
  def category_art(%{art: %{} = art} = assigns) when map_size(art) > 0 do
    assigns =
      assign(assigns,
        light: art["light"] || art["dark"],
        dark: art["dark"] || art["light"]
      )

    ~H"""
    <span class={@class} aria-hidden="true">
      <img src={@light} alt="" loading="lazy" class="dark:hidden" />
      <img src={@dark} alt="" loading="lazy" class="hidden dark:block" />
    </span>
    """
  end

  def category_art(assigns), do: ~H""

  attr :title, :string, required: true
  attr :text, :string, required: true
  slot :inner_block, required: true

  defp guided_message(assigns) do
    ~H"""
    <div class="guided-message">
      <h2 id="guided-message-title" class="guided-spotlight__title" tabindex="-1">{@title}</h2>
      <p class="guided-spotlight__text">{@text}</p>
      <div class="guided-spotlight__actions">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :primary, :boolean, default: false

  defp index_button(assigns) do
    ~H"""
    <button
      type="button"
      class={["btn rounded-full", if(@primary, do: "btn-primary", else: "btn-ghost")]}
      phx-click="set_builder_view"
      phx-value-mode="index"
    >
      Open the Index
    </button>
    """
  end

  defp guided_skeleton(assigns) do
    ~H"""
    <div
      id="guided-builder-skeleton"
      class="guided-cards"
      aria-busy="true"
      aria-label="Loading suggested tags"
    >
      <div class="guided-spotlight" aria-hidden="true">
        <span class="skeleton block h-3 w-28"></span>
        <span class="skeleton mt-4 block h-7 w-4/5"></span>
        <span class="skeleton mt-3 block h-4 w-3/5"></span>
        <span class="skeleton mt-6 block h-10 w-32 rounded-full"></span>
      </div>
      <ul class="guided-mix" aria-hidden="true">
        <li :for={_ <- 1..3} class="guided-mix__card">
          <div class="guided-mix__open">
            <span class="guided-mix__copy">
              <span class="skeleton block h-3 w-20"></span>
              <span class="skeleton mt-2 block h-4 w-4/5"></span>
            </span>
          </div>
        </li>
      </ul>
    </div>
    """
  end

  defp default_description(0), do: @default_description
  defp default_description(_sensitive), do: @sensitive_description
end
