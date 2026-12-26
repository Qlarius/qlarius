defmodule QlariusWeb.Live.Helpers.GuidedTagging do
  @moduledoc """
  Socket state for the guided Builder: loading the cards, counting showings,
  what happens to a card after a save, Skip, snooze or removal, and which card
  comes into view next. The `GuidedDeck` hook does the moving.
  """

  import Phoenix.Component, only: [assign: 3, update: 3]
  import Phoenix.LiveView, only: [connected?: 1, push_event: 3, start_async: 3]
  import Ecto.Query, only: [from: 2]

  alias Qlarius.Repo
  alias Qlarius.YouData.CategoryArtwork
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.TagRecommendations
  alias Qlarius.YouData.TagRecommendations.{Deck, History, Pause, Trust}
  alias Qlarius.YouData.TraitApplicability
  alias Qlarius.YouData.Traits.{Trait, TraitRelationship}

  @channel "builder"

  # Long enough to see the card turn complete before the next one slides in.
  @saved_pause_ms 1100

  @skipped_message "Skipped. You can change it anytime."

  def init(socket) do
    socket
    |> assign(:guided, %{
      status: :loading,
      deck: %Deck{},
      art: %{},
      very_personal: :ask,
      finished?: false,
      saves: 0
    })
    |> assign(:guided_started?, false)
    |> assign(:guided_recorded, MapSet.new())
  end

  @doc "Loads the cards the first time they are needed."
  def sync(socket, visible?) do
    if visible? and connected?(socket) and not socket.assigns.guided_started?,
      do: load(socket),
      else: socket
  end

  @doc """
  Counts a showing once the card reaches the middle of the row. The cards beside
  it only peek, so they don't count yet.
  """
  def seen(socket, id) do
    recorded = socket.assigns.guided_recorded
    card = Deck.card(socket.assigns.guided.deck, id)

    if match?(%{tags: []}, card) and id not in recorded and allowed?(socket, id) do
      History.record_shown(me_file_id(socket), [id], @channel)
      if card.returning?, do: History.record_return(me_file_id(socket), id)
      assign(socket, :guided_recorded, MapSet.put(recorded, id))
    else
      socket
    end
  end

  def loaded(socket, {:ok, loaded}) do
    socket
    |> put(
      status: :ready,
      deck: Deck.new(loaded.suggestions),
      art: loaded.art,
      very_personal: if(loaded.very_personal?, do: :included, else: :ask)
    )
    |> prune()
  end

  def loaded(socket, {:exit, _reason}), do: put(socket, status: :failed)

  def card?(socket, id), do: Deck.card(socket.assigns.guided.deck, id) != nil

  def open_card?(socket, id) do
    case Deck.card(socket.assigns.guided.deck, id) do
      nil -> false
      %{tags: []} -> allowed?(socket, id)
      _completed -> true
    end
  end

  defp allowed?(socket, id) do
    id in TraitApplicability.allowed_parent_ids(me_file_id(socket), [id])
  end

  @doc """
  The card a Skip was tapped on, or nil when it can't be skipped. Skipping one
  that came back uses up its second chance.
  """
  def skip_card(socket, id) do
    with %{tags: [], skippable?: true} = card <- Deck.card(socket.assigns.guided.deck, id),
         true <- allowed?(socket, id) do
      if card.returning?, do: History.record_return(me_file_id(socket), id)
      card
    else
      _ -> nil
    end
  end

  @doc """
  After a committed save. A skip completes its card like any other answer. Only
  values that were not there before are confirmed.
  """
  def saved(socket, trait_id, before) do
    tags = MeFiles.real_tags(me_file_id(socket), trait_id)
    open? = match?(%{tags: []}, Deck.card(socket.assigns.guided.deck, trait_id))
    socket = socket |> show_tags(trait_id, tags) |> refresh_after_change(trait_id)
    socket = if open?, do: advance_from(socket, trait_id), else: socket

    cond do
      tags -- before != [] -> confirm(socket, &message(me_file_id(socket), &1))
      tags == [] and open? -> confirm(socket, fn _saves -> @skipped_message end)
      true -> assign(socket, :save_message, nil)
    end
  end

  @doc "After tags were removed: a card with none left asks its question again."
  def tags_changed(socket, trait_id) do
    socket
    |> show_tags(trait_id, MeFiles.real_tags(me_file_id(socket), trait_id))
    |> refresh_after_change(trait_id)
  end

  def tags_changed_elsewhere(socket, trait_id) do
    socket =
      if card?(socket, trait_id) do
        refresh_card_values(socket, trait_id, MeFiles.real_tags(me_file_id(socket), trait_id))
      else
        socket
      end

    refresh_after_change(socket, trait_id)
  end

  @doc "The first Very personal card opened here asks for a yes before its editor."
  def ask_very_personal(socket, id) do
    card = Deck.card(socket.assigns.guided.deck, id)

    if card.sensitivity == 2 and socket.assigns.guided.very_personal == :ask and
         socket.assigns.sensitivity_prompt == nil,
       do: assign(socket, :sensitivity_prompt, :very_personal),
       else: socket
  end

  @doc "Puts focus back on the card whose editor just closed."
  def focus_card(socket, %{id: id}) do
    if card?(socket, id), do: focus(socket, "guided-open-#{id}"), else: socket
  end

  def focus_card(socket, _trait), do: socket

  def handle_event("guided_later", id, socket) do
    if match?(%{tags: []}, Deck.card(socket.assigns.guided.deck, id)) and allowed?(socket, id) do
      History.snooze(me_file_id(socket), id, @channel)
      socket |> replace_card(id) |> prune()
    else
      prune(socket)
    end
  end

  def handle_event("guided_very_personal_yes", _id, socket) do
    if asking?(socket) do
      Trust.include_very_personal(me_file_id(socket))
      socket |> put(very_personal: :included) |> assign(:sensitivity_prompt, nil)
    else
      socket
    end
  end

  def handle_event("guided_very_personal_later", _id, socket) do
    if asking?(socket) do
      Trust.put_off_very_personal(me_file_id(socket))
      slot = Deck.slot(socket.assigns.guided.deck, socket.assigns.trait_in_edit.id) || 0

      socket
      |> assign(:show_modal, false)
      |> assign(:sensitivity_prompt, nil)
      |> deal(&Deck.leave_out_very_personal/1)
      |> go_to_open(slot)
    else
      socket
    end
  end

  def handle_event("guided_very_personal_off", _id, socket) do
    Trust.leave_out_very_personal(me_file_id(socket))
    socket |> put(very_personal: :left_out) |> deal(&Deck.leave_out_very_personal/1)
  end

  def handle_event("guided_shuffle", _id, socket), do: socket |> prune() |> deal(&Deck.shuffle/1)

  def handle_event("guided_next", _id, socket) do
    if Deck.complete?(socket.assigns.guided.deck), do: next_set(socket), else: socket
  end

  def handle_event("guided_done", _id, socket) do
    Pause.pause_for_local_day(me_file_id(socket), socket.assigns.current_scope.user)
    socket |> put(finished?: true) |> focus("guided-message-title")
  end

  def handle_event("guided_keep_going", _id, socket) do
    Pause.resume(me_file_id(socket))
    socket = put(socket, finished?: false)

    if Deck.complete?(socket.assigns.guided.deck),
      do: next_set(socket),
      else: go_to_open(socket, 0)
  end

  def handle_event("guided_reload", _id, socket), do: load(socket)
  def handle_event(_event, _id, socket), do: socket

  defp asking?(%{assigns: assigns}),
    do: assigns.show_modal and assigns.sensitivity_prompt == :very_personal

  defp load(socket) do
    me_file_id = me_file_id(socket)

    socket
    |> assign(:guided_started?, true)
    |> put(status: :loading)
    |> start_async(:guided, fn -> suggestions(me_file_id) end)
  end

  defp suggestions(me_file_id) do
    suggestions =
      TagRecommendations.suggestions(me_file_id,
        sensitivity: Trust.builder_level(me_file_id),
        private_builder: true,
        second_chances: true
      )

    %{
      suggestions: suggestions,
      art: suggestions |> Enum.map(& &1.category_id) |> Enum.uniq() |> CategoryArtwork.urls(),
      very_personal?: Trust.very_personal_included?(me_file_id)
    }
  end

  defp refresh_after_change(%{assigns: %{guided: %{status: :ready}}} = socket, trait_id) do
    trigger? =
      Repo.exists?(
        from r in TraitRelationship,
          join: t in Trait,
          on: t.id == r.related_trait_id,
          where: r.kind == "prerequisite" and t.parent_trait_id == ^trait_id
      )

    if trigger? do
      loaded = suggestions(me_file_id(socket))
      requalify(socket, loaded.suggestions, loaded.art)
    else
      prune(socket)
    end
  end

  defp refresh_after_change(
         %{assigns: %{guided: %{status: :loading}, guided_started?: true}} = socket,
         _id
       ),
       do: load(socket)

  defp refresh_after_change(socket, _id), do: socket

  def prune(socket) do
    deck = socket.assigns.guided.deck
    requalify(socket, deck.pool, %{})
  end

  defp requalify(socket, pool, art) do
    deck = socket.assigns.guided.deck
    ids = Enum.map(pool ++ Enum.filter(deck.cards, &(&1.tags == [])), & &1.id)
    allowed = TraitApplicability.allowed_parent_ids(me_file_id(socket), ids)
    deck = Deck.requalify(deck, Enum.filter(pool, &(&1.id in allowed)), allowed)

    put(socket, deck: deck, art: Map.merge(socket.assigns.guided.art, art))
  end

  # The pool is loaded in one go, so a long session can run it down. Asking again
  # finds what has not been offered yet.
  defp next_set(socket) do
    socket = prune(socket)

    case Deck.next_set(socket.assigns.guided.deck) do
      {:ok, deck} -> socket |> put(deck: deck) |> go_to_open(0)
      :short -> load(socket)
    end
  end

  defp deal(socket, fun), do: update(socket, :guided, &%{&1 | deck: fun.(&1.deck)})

  defp replace_card(socket, id) do
    slot = Deck.slot(socket.assigns.guided.deck, id)
    socket = deal(socket, &Deck.drop(&1, id))
    if slot, do: go_to_open(socket, slot), else: socket
  end

  defp show_tags(socket, trait_id, tags) do
    socket |> refresh_card_values(trait_id, tags) |> focus_card(%{id: trait_id})
  end

  defp refresh_card_values(socket, trait_id, tags) do
    names = Enum.map(tags, fn {_id, name} -> name end)
    skip = if names == [], do: MeFiles.skipped_tag(me_file_id(socket), trait_id)

    deal(socket, &Deck.put_tags(&1, trait_id, names ++ List.wrap(skip), skip != nil))
  end

  # Called only for a card that was open. Changing an answer that was already
  # there keeps its card in view.
  defp advance_from(socket, trait_id) do
    slot = Deck.slot(socket.assigns.guided.deck, trait_id)
    go_to_open(socket, slot, @saved_pause_ms)
  end

  defp confirm(socket, message) do
    saves = socket.assigns.guided.saves + 1
    socket |> put(saves: saves) |> assign(:save_message, message.(saves))
  end

  # The second line says work is under way, so it only follows a queued match.
  defp message(me_file_id, saves) do
    if rem(saves, 2) == 0 and MeFiles.matching_in_progress?(me_file_id) do
      "Great! Your MeFile is hard at work finding relevant content and sponsors."
    else
      "Nice! Tag saved to your MeFile."
    end
  end

  # Brings the next unanswered card to the middle, or the closing card when the
  # set is done.
  defp go_to_open(socket, slot, delay \\ 0) do
    deck = socket.assigns.guided.deck

    case Deck.next_open(deck, slot) do
      %{id: id} -> go(socket, "guided-card-#{id}", delay)
      nil when deck.cards == [] -> focus(socket, "guided-message-title")
      nil -> go(socket, "guided-finish", delay)
    end
  end

  defp go(socket, id, delay) do
    push_event(socket, "guided_go", %{id: id, delay: delay, focus: not socket.assigns.editing})
  end

  # An open survey covers the cards and keeps its own focus.
  defp focus(%{assigns: %{editing: true}} = socket, _id), do: socket
  defp focus(socket, id), do: push_event(socket, "focus", %{id: id})

  defp put(socket, changes), do: update(socket, :guided, &Map.merge(&1, Map.new(changes)))

  defp me_file_id(socket), do: socket.assigns.current_scope.user.me_file.id
end
