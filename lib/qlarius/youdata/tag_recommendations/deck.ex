defmodule Qlarius.YouData.TagRecommendations.Deck do
  @moduledoc """
  The guided Builder's current set of three cards and what is left to deal.
  Pure state: a card only changes when the person acts on it, so the others keep
  their places in the row.
  """

  alias Qlarius.YouData.TagRecommendations

  @set_size 3

  defstruct pool: [], cards: [], set: 0, seen: MapSet.new(), closed: MapSet.new()

  def new(suggestions), do: deal(%__MODULE__{pool: suggestions}, suggestions)

  def card(%__MODULE__{cards: cards}, id), do: Enum.find(cards, &(&1.id == id))

  @doc "A card's place in the row, from 0."
  def slot(%__MODULE__{cards: cards}, id), do: Enum.find_index(cards, &(&1.id == id))

  @doc "The first unanswered card from `slot` on, then from the start of the row."
  def next_open(%__MODULE__{cards: cards}, slot) do
    {before, from} = Enum.split(cards, slot)
    Enum.find(from ++ before, &(&1.tags == []))
  end

  def complete?(%__MODULE__{cards: []}), do: false
  def complete?(%__MODULE__{cards: cards}), do: Enum.all?(cards, &(&1.tags != []))

  @doc """
  Shows what was saved on its card, a skip answer included. An empty list reopens
  the card.
  """
  def put_tags(%__MODULE__{} = deck, id, tags, skipped? \\ false) do
    cards =
      Enum.map(
        deck.cards,
        &if(&1.id == id, do: %{&1 | tags: tags, skipped?: skipped?}, else: &1)
      )

    closed = if tags == [], do: MapSet.delete(deck.closed, id), else: MapSet.put(deck.closed, id)
    %{deck | cards: cards, closed: closed}
  end

  @doc "Takes one card away for good and deals another in its place."
  def drop(%__MODULE__{} = deck, id) do
    deck = %{deck | closed: MapSet.put(deck.closed, id)}
    replace(deck, &(&1.id == id), waiting(deck))
  end

  @doc "Update the pool and replace inapplicable open cards without closing them for good."
  def requalify(%__MODULE__{} = deck, suggestions, allowed_ids) do
    deck = %{deck | pool: suggestions}

    case deck.cards do
      [] ->
        if suggestions == [], do: deck, else: deal(deck, available(deck))

      cards ->
        replace? = &(&1.tags == [] and &1.id not in allowed_ids)

        if Enum.any?(cards, replace?),
          do: replace(deck, replace?, waiting(deck)),
          else: deck
    end
  end

  @doc "Takes Very personal cards out for good. One that was just tagged stays."
  def leave_out_very_personal(%__MODULE__{} = deck) do
    ids = for %{sensitivity: 2, id: id} <- deck.pool, into: deck.closed, do: id
    deck = %{deck | closed: ids}
    replace(deck, &(&1.sensitivity == 2 and &1.tags == []), waiting(deck))
  end

  @doc """
  Swaps the unanswered cards for others. Answered ones stay, so progress through
  the set does too. Nothing is rejected: seen cards come round again.
  """
  def shuffle(%__MODULE__{} = deck) do
    {again, others} = deck |> available() |> Enum.split_with(&slot(deck, &1.id))
    replace(deck, &(&1.tags == []), others ++ again)
  end

  @doc "Deals the next set, or `:short` when the pool can't fill one."
  def next_set(%__MODULE__{} = deck) do
    next = deal(deck, available(deck))
    if length(next.cards) == @set_size, do: {:ok, next}, else: :short
  end

  defp deal(deck, suggestions) do
    cards =
      suggestions
      |> TagRecommendations.pick_cards(@set_size)
      |> Enum.map(&unanswered/1)

    mark_seen(%{deck | cards: cards, set: deck.set + 1})
  end

  defp replace(deck, replace?, fresh) do
    kept = Enum.reject(deck.cards, replace?)

    {cards, _} =
      deck.cards
      |> Enum.with_index()
      |> Enum.flat_map_reduce({fresh, kept}, fn {card, slot}, {fresh, hand} ->
        if replace?.(card), do: deal_one(fresh, hand, slot), else: {[card], {fresh, hand}}
      end)

    mark_seen(%{deck | cards: cards})
  end

  defp deal_one(fresh, hand, slot) do
    case TagRecommendations.next_card(fresh, hand, slot == 0) do
      nil ->
        {[], {fresh, hand}}

      suggestion ->
        {[unanswered(suggestion)], {List.delete(fresh, suggestion), [suggestion | hand]}}
    end
  end

  defp unanswered(suggestion), do: Map.merge(suggestion, %{tags: [], skipped?: false})

  defp waiting(deck), do: deck |> available() |> Enum.reject(&slot(deck, &1.id))

  defp available(deck) do
    {seen, unseen} =
      deck.pool
      |> Enum.reject(&(&1.id in deck.closed))
      |> Enum.split_with(&(&1.id in deck.seen))

    unseen ++ seen
  end

  defp mark_seen(deck) do
    %{deck | seen: MapSet.union(deck.seen, MapSet.new(deck.cards, & &1.id))}
  end
end
