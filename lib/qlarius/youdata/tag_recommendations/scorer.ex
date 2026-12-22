defmodule Qlarius.YouData.TagRecommendations.Scorer do
  @moduledoc """
  What answering each unanswered parent could newly match, for one MeFile.

  Pure. It tries hypothetical answers against the targeting snapshot with the
  same rules population sync uses, and never writes a tag or runs a reconcile.
  A path counts only if it needs no change to an existing answer, contains no
  Anti-Trait match, and could be given as one real answer per parent.
  """

  # A path needing two new answers is worth less than half of one needing one.
  @second_answer_weight 0.4

  @doc """
  Returns `%{parent_id => %{near_match: 0..1, creator: 0..1}}`, leaving out
  parents with nothing to add.

  `inputs` holds `:offers` (keys already offered), `:completed` (run id to
  completed count), `:remaining` throttled slots, `:category_cap`, and
  `:active_by_category`.
  """
  def score(%{targets: targets, satisfied: satisfied}, inputs, candidate_ids) do
    eligible = MapSet.new(candidate_ids)

    totals =
      Enum.reduce(targets, %{}, fn target, acc ->
        target
        |> paths(Map.get(satisfied, target.id, MapSet.new()), eligible)
        |> Enum.reduce(acc, &add_path/2)
      end)

    raw =
      Map.new(totals, fn {parent_id, total} ->
        {parent_id,
         %{
           near_match: combine(total, :runs, &open_run_count(&1, inputs)),
           creator: combine(total, :boosts, &boost_count/1)
         }}
      end)

    normalize(raw)
  end

  defp paths(target, satisfied, eligible) do
    {better, current} = split_at_winner(target.bands, satisfied)
    current_keys = current |> runs() |> MapSet.new(& &1.key)
    answers = Map.filter(target.answers, fn {parent_id, _} -> parent_id in eligible end)

    if better == [] or answers == %{} do
      []
    else
      for band <- better,
          not hit?(band.anti, satisfied),
          {parents, places} <- band_paths(band, satisfied, answers) do
        {_better, winner} = split_at_winner(target.bands, MapSet.union(satisfied, places))

        %{
          parents: parents,
          runs: Enum.reject(runs(winner), &(&1.key in current_keys)),
          boost: if(target.boosts > 0, do: {target.id, target.boosts})
        }
      end
    end
  end

  # The bands tighter than the one this MeFile is in, and that band.
  defp split_at_winner(bands, satisfied) do
    case Enum.split_while(bands, &(not matches?(&1, satisfied))) do
      {better, [winner | _]} -> {better, winner}
      {better, []} -> {better, nil}
    end
  end

  defp matches?(band, satisfied),
    do: Enum.all?(band.include, &(&1 in satisfied)) and not hit?(band.anti, satisfied)

  defp hit?(positions, satisfied), do: Enum.any?(positions, &(&1 in satisfied))

  defp runs(nil), do: []
  defp runs(band), do: band.runs

  defp band_paths(band, satisfied, answers) do
    missing = Enum.reject(band.include, &(&1 in satisfied))

    partial =
      for {parent_id, answer} <- answers, {covered, places} <- covers(answer, band, missing) do
        {parent_id, covered, places}
      end

    complete = MapSet.new(missing)

    case for({id, covered, places} <- partial, covered == complete, do: {[id], places}) do
      [] ->
        for {a, covered_a, places_a} <- partial,
            {b, covered_b, places_b} <- partial,
            a < b,
            MapSet.union(covered_a, covered_b) == complete,
            do: {[a, b], MapSet.union(places_a, places_b)}

      single ->
        single
    end
  end

  # Which missing groups one real answer to this parent would satisfy.
  defp covers(%{multi?: multi?, options: options}, band, missing) do
    usable =
      for option <- options,
          not Enum.any?(option, &(&1 in band.anti)),
          covered = Enum.filter(missing, &(&1 in option)),
          covered != [],
          do: {MapSet.new(covered), MapSet.new(option)}

    if multi? do
      picks =
        for position <- missing,
            pick = Enum.find(usable, fn {covered, _} -> position in covered end),
            do: pick

      case picks do
        [] ->
          []

        _ ->
          [
            Enum.reduce(picks, fn {c, p}, {cs, ps} ->
              {MapSet.union(c, cs), MapSet.union(p, ps)}
            end)
          ]
      end
    else
      usable
    end
  end

  defp add_path(%{parents: parents} = path, acc) do
    step = if match?([_], parents), do: :one, else: :two

    Enum.reduce(parents, acc, fn parent_id, acc ->
      total = Map.get(acc, parent_id, %{one: empty(), two: empty()})

      Map.put(
        acc,
        parent_id,
        Map.update!(total, step, fn found ->
          %{
            runs: Enum.reduce(path.runs, found.runs, &Map.put(&2, &1.key, &1)),
            boosts: if(path.boost, do: put_boost(found.boosts, path.boost), else: found.boosts)
          }
        end)
      )
    end)
  end

  defp empty, do: %{runs: %{}, boosts: %{}}
  defp put_boost(boosts, {target_id, count}), do: Map.put(boosts, target_id, count)

  # Something one answer already reaches is not counted again for two.
  defp combine(total, kind, count) do
    one = Map.fetch!(total.one, kind)
    two = Map.drop(Map.fetch!(total.two, kind), Map.keys(one))
    count.(one) + @second_answer_weight * count.(two)
  end

  defp boost_count(boosts), do: boosts |> Map.values() |> Enum.sum()

  # Runs that would really become offers: not already offered or finished, and
  # no more throttled ones than activation leaves room for.
  defp open_run_count(runs, inputs) do
    open =
      for {{_campaign_id, run_id} = key, run} <- runs,
          key not in inputs.offers,
          Map.get(inputs.completed, run_id, 0) < run.frequency,
          do: run

    {throttled, unthrottled} = Enum.split_with(open, & &1.throttled?)
    length(unthrottled) + min(within_category_caps(throttled, inputs), inputs.remaining)
  end

  defp within_category_caps(runs, %{category_cap: nil}), do: length(runs)

  defp within_category_caps(runs, inputs) do
    runs
    |> Enum.frequencies_by(& &1.capped_category)
    |> Enum.reduce(0, fn
      {nil, count}, sum ->
        sum + count

      {category, count}, sum ->
        room = max(inputs.category_cap - Map.get(inputs.active_by_category, category, 0), 0)
        sum + min(count, room)
    end)
  end

  # Log scale, for the same reason as broad demand.
  defp normalize(raw) do
    max_near = raw |> Enum.map(fn {_, s} -> s.near_match end) |> Enum.max(fn -> 0 end)
    max_creator = raw |> Enum.map(fn {_, s} -> s.creator end) |> Enum.max(fn -> 0 end)

    for {parent_id, s} <- raw, s.near_match > 0 or s.creator > 0, into: %{} do
      {parent_id,
       %{near_match: scale(s.near_match, max_near), creator: scale(s.creator, max_creator)}}
    end
  end

  defp scale(value, max) when value > 0 and max > 0,
    do: :math.log(1 + value) / :math.log(1 + max)

  defp scale(_value, _max), do: 0.0
end
