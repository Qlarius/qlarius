defmodule Qlarius.YouData.TagRecommendations.Opportunity do
  @moduledoc """
  Personalized scores for `TagRecommendations`, behind `MEFILE_SCORING_MODE`.

  Always safe to ignore: a cold snapshot, a crash or a slow run gives an empty
  map, and suggestions keep their Essentials and editorial order. `shadow` runs
  in the background after the page has its answer and logs only how the two
  orders differ, never which tags or whose MeFile.
  """

  import Ecto.Query

  require Logger

  alias Qlarius.Repo
  alias Qlarius.Sponster.{AdEvent, Offer, Offers}
  alias Qlarius.Sponster.Campaigns.CampaignFilters
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.TagRecommendations.{Rollout, Scorer, TargetingSnapshot}

  @timeout_ms 750
  @shown_cards 4

  @doc """
  Scores for the given candidate ids. `rank` takes a score map and returns
  ordered ids, and is called only to compare the two orders in shadow mode.
  """
  def load(_me_file_id, [], _rank), do: %{}

  def load(me_file_id, candidate_ids, rank) do
    case Rollout.scoring_mode() do
      :off ->
        %{}

      :on ->
        me_file_id |> run(candidate_ids) |> elem(1)

      :shadow ->
        Task.Supervisor.start_child(Qlarius.TaskSupervisor, fn ->
          compare(me_file_id, candidate_ids, rank)
        end)

        %{}
    end
  end

  @doc "Scores one MeFile in the calling process: `{:ok, scores}` or `:cold`."
  def compute(me_file_id, candidate_ids) do
    case TargetingSnapshot.fetch(held_trait_ids(me_file_id)) do
      {:ok, targeting} -> {:ok, Scorer.score(targeting, inputs(me_file_id), candidate_ids)}
      :cold -> :cold
    end
  end

  # Runs apart from the caller so a crash or a slow query costs it nothing.
  defp run(me_file_id, candidate_ids) do
    started = System.monotonic_time()

    task =
      Task.Supervisor.async_nolink(Qlarius.TaskSupervisor, fn ->
        compute(me_file_id, candidate_ids)
      end)

    result =
      case Task.yield(task, @timeout_ms) || Task.shutdown(task, :brutal_kill) do
        {:ok, {:ok, scores}} -> {:scored, scores}
        {:ok, :cold} -> {:cold, %{}}
        {:exit, _reason} -> {:failed, %{}}
        nil -> {:timeout, %{}}
      end

    :telemetry.execute(
      [:qlarius, :tag_recommendations, :score],
      %{duration: System.monotonic_time() - started},
      %{result: elem(result, 0)}
    )

    result
  end

  defp compare(me_file_id, candidate_ids, rank) do
    started = System.monotonic_time()
    {result, scores} = run(me_file_id, candidate_ids)
    ms = System.convert_time_unit(System.monotonic_time() - started, :native, :millisecond)

    before = Enum.take(rank.(%{}), @shown_cards)
    scored = Enum.take(rank.(scores), @shown_cards)

    Logger.info(
      "TagRecommendations shadow: result=#{result} ms=#{ms} candidates=#{length(candidate_ids)} " <>
        "scored=#{map_size(scores)} top_kept=#{length(before -- (before -- scored))}/#{length(before)} " <>
        "first_changed=#{List.first(before) != List.first(scored)}"
    )
  end

  defp held_trait_ids(me_file_id) do
    Repo.all(from t in MeFileTag, where: t.me_file_id == ^me_file_id, select: t.trait_id)
  end

  defp inputs(me_file_id) do
    now = NaiveDateTime.utc_now(:second)

    %{
      offers: offered_keys(me_file_id),
      completed: completed_counts(me_file_id),
      remaining: Offers.throttle_budget(me_file_id, now).remaining,
      category_cap: Offers.ptp_max_active_per_category(),
      active_by_category: active_by_category(me_file_id, now)
    }
  end

  defp offered_keys(me_file_id) do
    from(o in Offer,
      where: o.me_file_id == ^me_file_id,
      select: {o.campaign_id, o.media_run_id}
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp completed_counts(me_file_id) do
    from(e in AdEvent,
      where: e.me_file_id == ^me_file_id and e.is_offer_complete == true,
      group_by: e.media_run_id,
      select: {e.media_run_id, count(e.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp active_by_category(me_file_id, now) do
    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      join: p in assoc(o, :media_piece),
      join: ac in assoc(p, :ad_category),
      where: o.me_file_id == ^me_file_id and o.is_current == true and o.is_throttled == true,
      where: c.is_ptp == true,
      select: {ac.category_id, ac.id}
    )
    |> CampaignFilters.live_now(now)
    |> Repo.all()
    |> Enum.frequencies_by(fn {category_id, row_id} ->
      TargetingSnapshot.category_key(category_id, row_id)
    end)
  end
end
