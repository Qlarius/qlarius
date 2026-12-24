defmodule QlariusWeb.Components.GuidedBuilder do
  @moduledoc """
  The guided side of MeFile Builder: a row of three tags to swipe through, then
  a card that closes the set. Styles are the `.guided-*` rules in app.css, and
  the `GuidedDeck` hook moves between cards. Every card is complete as text;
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
  @default_description "Add it now, change it whenever you like."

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
  attr :save_message, :string, default: nil
  attr :tag_count, :integer, default: 0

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
            text={"#{saved_count(@tag_count)}Come back whenever you like."}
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
          <.card_row deck={@guided.deck} art={@guided.art} />
      <% end %>

      <p id="builder-save-status" role="status" class="guided-status guided-status--row">
        <.save_confirmation message={@save_message} count={@guided.saves} />
      </p>
    </section>
    """
  end

  attr :deck, :map, required: true
  attr :art, :map, required: true

  # The id names the set, so a new set mounts fresh at its first card.
  defp card_row(assigns) do
    assigns =
      assign(assigns,
        complete?: Deck.complete?(assigns.deck),
        total: length(assigns.deck.cards)
      )

    ~H"""
    <div
      id={"guided-deck-#{@deck.set}"}
      class="guided-deck"
      phx-hook="GuidedDeck"
      data-start={start_id(@deck)}
    >
      <div class="guided-scroller">
        <ol class="guided-track" aria-label="Suggested tags">
          <.tag_card
            :for={{card, index} <- Enum.with_index(@deck.cards)}
            :key={card.id}
            card={card}
            index={index}
            art={@art}
          />
          <.finish_card :if={@complete?} total={@total} />
        </ol>
      </div>
      <div class="guided-foot">
        <button
          :if={!@complete?}
          id="guided-shuffle"
          type="button"
          class="guided-quiet guided-foot__start"
          phx-click="guided_shuffle"
        >
          <.icon name="hero-arrow-path" class="h-4 w-4" /> Shuffle
        </button>
        <div class="guided-dots" role="group" aria-label="Go to a card">
          <button
            :for={{card, index} <- Enum.with_index(@deck.cards)}
            type="button"
            class={["guided-dot", card.tags != [] && "guided-dot--done"]}
            data-go={"guided-card-#{card.id}"}
            aria-label={"Tag #{index + 1} of #{@total}, #{if card.tags == [], do: "not added yet", else: "added"}"}
          ></button>
          <button
            :if={@complete?}
            type="button"
            class="guided-dot guided-dot--done"
            data-go="guided-finish"
            aria-label="Set complete"
          ></button>
        </div>
        <button
          :if={!@complete?}
          id="guided-done"
          type="button"
          class="guided-quiet guided-foot__end"
          phx-click="guided_done"
        >
          Done for now
        </button>
      </div>
    </div>
    """
  end

  attr :message, :string, default: nil
  attr :count, :integer, required: true

  @doc """
  The line after a save, which fades by itself. The id changes with every save,
  so a second one starts the timer again even when the words are the same.
  """
  def save_confirmation(assigns) do
    ~H"""
    <span :if={@message} id={"builder-save-message-#{@count}"} class="guided-status__message">
      {@message}
    </span>
    """
  end

  defp saved_count(0), do: ""
  defp saved_count(1), do: "1 tag is saved to your MeFile. "
  defp saved_count(count), do: "#{count} tags are saved to your MeFile. "

  defp start_id(deck) do
    case Deck.next_open(deck, 0) do
      nil -> "guided-finish"
      card -> "guided-card-#{card.id}"
    end
  end

  attr :card, :map, required: true
  attr :index, :integer, required: true
  attr :art, :map, required: true

  defp tag_card(assigns) do
    ~H"""
    <li
      id={"guided-card-#{@card.id}"}
      class={["guided-card", @card.tags != [] && "guided-card--saved"]}
      style={"--guided-place: #{@index}"}
      data-open-id={@card.tags == [] && @card.id}
      aria-labelledby={"guided-title-#{@card.id}"}
    >
      <div class="guided-card__head">
        <.category_art art={@art[@card.category_id]} class="guided-art" />
        <p class="guided-eyebrow">
          <span :if={@card.category}>{@card.category}</span>
          <.sensitivity_level :if={@card.sensitivity > 0} score={@card.sensitivity} />
          <span :if={@card.reason} class="guided-reason">{@card.reason}</span>
        </p>
      </div>
      <h2 id={"guided-title-#{@card.id}"} class="guided-card__title">{@card.prompt}</h2>
      <%= if @card.tags == [] do %>
        <p class="guided-card__text">
          {@card.description || default_description(@card.sensitivity)}
        </p>
        <div class="guided-card__actions">
          <button
            id={"guided-open-#{@card.id}"}
            type="button"
            class="btn btn-primary w-full rounded-full @min-[32rem]:w-auto"
            phx-click="guided_open"
            phx-value-id={@card.id}
            data-focus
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
    </li>
    """
  end

  attr :total, :integer, required: true

  defp finish_card(assigns) do
    ~H"""
    <li
      id="guided-finish"
      class="guided-card guided-card--saved guided-finish"
      aria-labelledby="guided-finish-title"
    >
      <.icon name="hero-check-circle-solid" class="guided-finish__check" />
      <h2 id="guided-finish-title" class="guided-card__title" tabindex="-1" data-focus>
        Nice work! You added {if @total == 1, do: "a tag", else: "#{@total} tags"}.
      </h2>
      <p class="guided-card__text">
        This is a good place to stop, or keep going if you like.
      </p>
      <div class="guided-card__actions">
        <button
          id="guided-next-button"
          type="button"
          class="btn btn-primary w-full rounded-full @min-[32rem]:w-auto"
          phx-click="guided_next"
        >
          Load 3 more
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
    </li>
    """
  end

  attr :card, :map, required: true

  defp saved_tags(assigns) do
    ~H"""
    <div class="guided-saved">
      <p class="guided-saved__label">
        <.icon name="hero-check-circle-solid" class="guided-saved__check" /> Tag added
      </p>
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
        data-focus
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
      <h2 id="guided-message-title" class="guided-card__title" tabindex="-1">{@title}</h2>
      <p class="guided-card__text">{@text}</p>
      <div class="guided-card__actions">{render_slot(@inner_block)}</div>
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
      class="guided-deck"
      aria-busy="true"
      aria-label="Loading suggested tags"
    >
      <div class="guided-scroller" aria-hidden="true">
        <div class="guided-track">
          <div :for={index <- 0..1} class="guided-card" data-peek={index > 0}>
            <span class="skeleton block h-3 w-28"></span>
            <span class="skeleton mt-5 block h-7 w-4/5"></span>
            <span class="skeleton mt-3 block h-4 w-3/5"></span>
            <span class="skeleton mt-8 block h-10 w-32 rounded-full"></span>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp default_description(0), do: @default_description
  defp default_description(_sensitive), do: @sensitive_description
end
