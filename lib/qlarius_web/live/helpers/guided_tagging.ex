defmodule QlariusWeb.Live.Helpers.GuidedTagging do
  @moduledoc """
  Socket state for the guided Builder: loading the cards, counting showings,
  and what happens to a card after a save, Skip, snooze or removal.
  """

  import Phoenix.Component, only: [assign: 3, update: 3]
  import Phoenix.LiveView, only: [connected?: 1, push_event: 3, start_async: 3]

  alias Qlarius.YouData.CategoryArtwork
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.TagRecommendations
  alias Qlarius.YouData.TagRecommendations.{Deck, History, Pause, Trust}

  @channel "builder"

  def init(socket) do
    socket
    |> assign(:guided, %{
      status: :loading,
      deck: %Deck{},
      art: %{},
      hidden: [],
      very_personal: :ask,
      finished?: false,
      stop?: false,
      stop_seen?: false,
      saves: 0
    })
    |> assign(:guided_started?, false)
    |> assign(:guided_recorded, MapSet.new())
  end

  @doc "Loads on first view and counts the cards on screen. Hidden cards never count."
  def sync(socket, visible?) do
    cond do
      not visible? or not connected?(socket) -> socket
      not socket.assigns.guided_started? -> load(socket)
      true -> record_shown(socket)
    end
  end

  def loaded(socket, {:ok, loaded}) do
    put(socket,
      status: :ready,
      deck: Deck.new(loaded.suggestions),
      art: loaded.art,
      hidden: loaded.hidden,
      very_personal: if(loaded.very_personal?, do: :included, else: :ask)
    )
  end

  def loaded(socket, {:exit, _reason}), do: put(socket, status: :failed)

  def card?(socket, id), do: Deck.card(socket.assigns.guided.deck, id) != nil

  @doc """
  After a committed save. Only values that were not there before are confirmed;
  a Skip or an unchanged answer adds nothing.
  """
  def saved(socket, trait_id, before) do
    tags = MeFiles.real_tags(me_file_id(socket), trait_id)
    added = tags -- before

    socket =
      cond do
        tags == [] -> replace_card(socket, trait_id)
        true -> show_tags(socket, trait_id, tags, before == [])
      end

    if added == [], do: assign(socket, :save_message, nil), else: confirm(socket)
  end

  @doc "After tags were removed: a card with none left asks its question again."
  def tags_changed(socket, trait_id) do
    show_tags(socket, trait_id, MeFiles.real_tags(me_file_id(socket), trait_id), false)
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
    if card?(socket, id) do
      History.snooze(me_file_id(socket), id, @channel)
      replace_card(socket, id)
    else
      socket
    end
  end

  def handle_event("guided_not_interested", id, socket) do
    if card?(socket, id) do
      History.not_interested(me_file_id(socket), id, @channel)
      socket |> replace_card(id) |> put(hidden: History.hidden(me_file_id(socket)))
    else
      socket
    end
  end

  def handle_event("guided_restore", id, socket) when is_integer(id) do
    History.restore(me_file_id(socket), id)
    load(socket)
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

      socket
      |> assign(:show_modal, false)
      |> assign(:sensitivity_prompt, nil)
      |> deal(&Deck.leave_out_very_personal/1)
      |> focus_first()
    else
      socket
    end
  end

  def handle_event("guided_very_personal_off", _id, socket) do
    Trust.leave_out_very_personal(me_file_id(socket))
    socket |> put(very_personal: :left_out) |> deal(&Deck.leave_out_very_personal/1)
  end

  def handle_event("guided_shuffle", _id, socket), do: deal(socket, &Deck.shuffle/1)

  def handle_event("guided_next", _id, socket) do
    socket |> put(stop?: false) |> deal(&Deck.next/1) |> focus_first()
  end

  def handle_event("guided_done", _id, socket) do
    Pause.pause_for_local_day(me_file_id(socket), socket.assigns.current_scope.user)
    socket |> put(finished?: true, stop?: false) |> focus("guided-message-title")
  end

  def handle_event("guided_keep_going", _id, socket) do
    Pause.resume(me_file_id(socket))
    socket |> put(finished?: false) |> deal(&Deck.next/1) |> focus_first()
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
    |> start_async(:guided, fn ->
      suggestions =
        TagRecommendations.suggestions(me_file_id, sensitivity: Trust.builder_level(me_file_id))

      %{
        suggestions: suggestions,
        art: suggestions |> Enum.map(& &1.category_id) |> Enum.uniq() |> CategoryArtwork.urls(),
        hidden: History.hidden(me_file_id),
        very_personal?: Trust.very_personal_included?(me_file_id)
      }
    end)
  end

  defp record_shown(socket) do
    guided = socket.assigns.guided
    recorded = socket.assigns.guided_recorded

    new =
      if guided.finished?,
        do: [],
        else: Enum.reject(Deck.open_ids(guided.deck), &(&1 in recorded))

    History.record_shown(me_file_id(socket), new, @channel)
    assign(socket, :guided_recorded, MapSet.union(recorded, MapSet.new(new)))
  end

  defp deal(socket, fun), do: update(socket, :guided, &%{&1 | deck: fun.(&1.deck)})

  defp replace_card(socket, id) do
    if card?(socket, id),
      do: socket |> deal(&Deck.drop(&1, id)) |> focus_first(),
      else: update(socket, :guided, &%{&1 | deck: Deck.drop(&1.deck, id)})
  end

  defp show_tags(socket, trait_id, tags, new?) do
    names = Enum.map(tags, fn {_id, name} -> name end)

    socket
    |> update(:guided, fn guided ->
      deck = Deck.put_tags(guided.deck, trait_id, names)
      deck = if new? and names != [], do: Deck.count_new(deck, trait_id), else: deck
      stop? = Deck.natural_stop?(deck) and not guided.stop_seen?
      %{guided | deck: deck, stop?: guided.stop? or stop?, stop_seen?: guided.stop_seen? or stop?}
    end)
    |> focus_card(%{id: trait_id})
  end

  defp confirm(socket) do
    saves = socket.assigns.guided.saves + 1

    socket
    |> put(saves: saves)
    |> assign(:save_message, message(me_file_id(socket), saves))
  end

  # The second line says work is under way, so it only follows a queued match.
  defp message(me_file_id, saves) do
    if rem(saves, 2) == 0 and MeFiles.matching_in_progress?(me_file_id) do
      "Great! Your MeFile is hard at work finding relevant content and sponsors."
    else
      "Nice! Tag saved to your MeFile."
    end
  end

  defp focus_first(socket) do
    case socket.assigns.guided.deck.cards do
      [%{id: id} | _] -> focus(socket, "guided-open-#{id}")
      [] -> focus(socket, "guided-message-title")
    end
  end

  # An open survey covers the cards and keeps its own focus.
  defp focus(%{assigns: %{editing: true}} = socket, _id), do: socket
  defp focus(socket, id), do: push_event(socket, "focus", %{id: id})

  defp put(socket, changes), do: update(socket, :guided, &Map.merge(&1, Map.new(changes)))

  defp me_file_id(socket), do: socket.assigns.current_scope.user.me_file.id
end
