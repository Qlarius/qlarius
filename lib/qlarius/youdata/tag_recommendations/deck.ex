defmodule Qlarius.YouData.TagRecommendations.Deck do
  @moduledoc """
  The cards on the guided Builder and what is left to deal. Pure state: a card
  only moves when the person acts on it, so the others stay put.
  """

  alias Qlarius.YouData.TagRecommendations

  @card_count 4
  @natural_stop 3

  defstruct pool: [], cards: [], seen: MapSet.new(), closed: MapSet.new(), tagged: MapSet.new()

  def new(suggestions) do
    deal(%__MODULE__{pool: suggestions}, suggestions)
  end

  @doc "Cards still waiting for an answer, which are the ones a showing counts for."
  def open_ids(%__MODULE__{cards: cards}), do: for(%{tags: []} = card <- cards, do: card.id)

  def card(%__MODULE__{cards: cards}, id), do: Enum.find(cards, &(&1.id == id))

  def any_saved?(%__MODULE__{cards: cards}), do: Enum.any?(cards, &(&1.tags != []))

  @doc "Shows what was saved on its card. An empty list reopens the card."
  def put_tags(%__MODULE__{} = deck, id, tags) do
    cards = Enum.map(deck.cards, &if(&1.id == id, do: %{&1 | tags: tags}, else: &1))
    closed = if tags == [], do: MapSet.delete(deck.closed, id), else: MapSet.put(deck.closed, id)
    %{deck | cards: cards, closed: closed}
  end

  def count_new(%__MODULE__{} = deck, id), do: %{deck | tagged: MapSet.put(deck.tagged, id)}

  @doc "Three newly tagged traits is a good place to stop."
  def natural_stop?(%__MODULE__{tagged: tagged}), do: MapSet.size(tagged) >= @natural_stop

  @doc "Takes one card away for good and deals another in its place."
  def drop(%__MODULE__{} = deck, id) do
    replace(%{deck | closed: MapSet.put(deck.closed, id)}, &(&1.id == id))
  end

  @doc "Takes Very personal cards out for good. One that was just tagged stays."
  def leave_out_very_personal(%__MODULE__{} = deck) do
    ids = for %{sensitivity: 2, id: id} <- deck.pool, into: deck.closed, do: id
    replace(%{deck | closed: ids}, &(&1.sensitivity == 2 and &1.tags == []))
  end

  @doc "Deals new cards where answers were just saved."
  def next(%__MODULE__{} = deck), do: replace(deck, &(&1.tags != []))

  @doc "Deals a new set. Nothing is rejected: seen cards come round again."
  def shuffle(%__MODULE__{} = deck) do
    current = MapSet.new(deck.cards, & &1.id)
    {again, others} = deck |> available() |> Enum.split_with(&(&1.id in current))
    deal(deck, others ++ again)
  end

  defp deal(deck, suggestions) do
    cards =
      suggestions
      |> TagRecommendations.pick_cards(@card_count)
      |> Enum.map(&Map.put(&1, :tags, []))

    mark_seen(%{deck | cards: cards})
  end

  defp replace(deck, replace?) do
    current = MapSet.new(deck.cards, & &1.id)
    kept = Enum.reject(deck.cards, replace?)
    fresh = deck |> available() |> Enum.reject(&(&1.id in current))

    {cards, _} =
      deck.cards
      |> Enum.with_index()
      |> Enum.flat_map_reduce({fresh, kept}, fn {card, slot}, {fresh, hand} ->
        if replace?.(card), do: deal_one(fresh, hand, slot), else: {[card], {fresh, hand}}
      end)

    mark_seen(%{deck | cards: cards})
  end

  defp deal_one(fresh, hand, slot) do
    case Enum.find(fresh, &fits?(&1, hand, slot)) || (hand == [] && List.first(fresh)) do
      suggestion when is_map(suggestion) ->
        {[Map.put(suggestion, :tags, [])], {List.delete(fresh, suggestion), [suggestion | hand]}}

      _none ->
        {[], {fresh, hand}}
    end
  end

  # The same limits as a new hand: one per category, one sensitive tag at a
  # time, and not in the spotlight.
  defp fits?(suggestion, hand, slot) do
    not Enum.any?(hand, &(&1.category_id == suggestion.category_id)) and
      (not TagRecommendations.sensitive?(suggestion) or
         (slot > 0 and not Enum.any?(hand, &TagRecommendations.sensitive?/1)))
  end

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
