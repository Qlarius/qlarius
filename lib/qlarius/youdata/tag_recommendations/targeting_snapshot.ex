defmodule Qlarius.YouData.TagRecommendations.TargetingSnapshot do
  @moduledoc """
  A per-node, read-only copy of live targeting, so scoring suggestions never
  re-reads it from the database. It holds nothing about any person.

  `build/0` runs in one Oban job and `publish/1` sends the result to every
  node. Each node keeps it only when it is newer than what it has, and stops
  using it after `max_age_ms/0`. With none, `fetch/0` returns `:cold`, asks for
  a refresh, and suggestions fall back to Essentials and editorial order.

  Trait group membership is indexed by trait, and a target refers to its groups
  by position. Scoring one MeFile therefore looks up only the traits it holds,
  however large the groups are.
  """

  use GenServer

  import Ecto.Query

  alias Qlarius.Jobs.RefreshTargetingSnapshotWorker
  alias Qlarius.Repo

  alias Qlarius.Sponster.Campaigns.{
    Bid,
    CampaignFilters,
    TargetBand,
    TargetBandTraitGroup,
    TraitGroup,
    TraitGroupTrait
  }

  alias Qlarius.Tiqit.ContentAudienceTarget
  alias Qlarius.YouData.Traits.Trait

  @topic "targeting_snapshot"
  @table __MODULE__
  @max_age_ms :timer.minutes(30)

  # Someone may still be reading the table a new snapshot replaces.
  @retire_after_ms :timer.seconds(30)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def max_age_ms, do: @max_age_ms

  @doc "Every target, and the group positions that the given traits satisfy."
  def fetch(held_trait_ids) do
    with [{:current, _version, table, loaded_at}] <- lookup(@table, :current),
         true <- now_ms() - loaded_at < @max_age_ms do
      {:ok, read(table, held_trait_ids)}
    else
      _ -> cold()
    end
  rescue
    ArgumentError -> cold()
  end

  def version do
    case lookup(@table, :current) do
      [{:current, version, _table, _loaded_at}] -> version
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  def publish(snapshot) do
    Phoenix.PubSub.broadcast(Qlarius.PubSub, @topic, {:targeting_snapshot, snapshot})
  end

  @doc "Installs a snapshot on this node only. Returns `:ok` or `:stale`."
  def install(snapshot), do: GenServer.call(__MODULE__, {:install, snapshot})

  @doc "Drops this node's snapshot."
  def clear, do: GenServer.call(__MODULE__, :clear)

  defp cold do
    RefreshTargetingSnapshotWorker.request()
    :cold
  end

  defp read(table, held_trait_ids) do
    satisfied =
      for trait_id <- Enum.uniq(held_trait_ids),
          {_key, places} <- :ets.lookup(table, {:trait, trait_id}),
          {target_id, position} <- places,
          reduce: %{} do
        acc ->
          Map.update(acc, target_id, MapSet.new([position]), &MapSet.put(&1, position))
      end

    targets = :ets.select(table, [{{{:target, :_}, :"$1"}, [], [:"$1"]}])
    %{targets: targets, satisfied: satisfied}
  end

  defp lookup(table, key), do: :ets.lookup(table, key)
  defp now_ms, do: System.monotonic_time(:millisecond)

  ## Server

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])
    Phoenix.PubSub.subscribe(Qlarius.PubSub, @topic)
    {:ok, %{}}
  end

  @impl true
  def handle_call({:install, snapshot}, _from, state), do: {:reply, put(snapshot), state}

  def handle_call(:clear, _from, state) do
    retire_current()
    :ets.delete(@table, :current)
    {:reply, :ok, state}
  end

  @impl true
  def handle_info({:targeting_snapshot, snapshot}, state) do
    put(snapshot)
    {:noreply, state}
  end

  def handle_info({:retire, table}, state) do
    :ets.delete(table)
    {:noreply, state}
  end

  # Two refresh jobs can overlap and finish in either order.
  defp put(snapshot) do
    if snapshot.version > (version() || 0) do
      table = :ets.new(:targeting_snapshot_data, [:protected, read_concurrency: true])
      :ets.insert(table, for(t <- snapshot.targets, do: {{:target, t.id}, t}))
      :ets.insert(table, for({id, places} <- snapshot.traits, do: {{:trait, id}, places}))
      retire_current()
      :ets.insert(@table, {:current, snapshot.version, table, now_ms()})
      :ok
    else
      :stale
    end
  end

  defp retire_current do
    case lookup(@table, :current) do
      [{:current, _version, table, _loaded_at}] ->
        Process.send_after(self(), {:retire, table}, @retire_after_ms)

      [] ->
        :ok
    end
  end

  ## Build

  @doc "Reads live targeting in a fixed number of queries."
  def build(now \\ NaiveDateTime.utc_now()) do
    # Taken before the reads, from the one clock every node shares. A build that
    # started later has seen at least as much.
    version = database_time()
    runs = runs_by_band(now)
    boosts = boost_counts()
    links = band_groups(Map.keys(runs), Map.keys(boosts))
    traits = group_traits(links |> Enum.map(& &1.group_id) |> Enum.uniq())
    multi_parents = multi_select_parents(traits)

    {targets, places} =
      links
      |> Enum.group_by(& &1.target_id)
      |> Enum.map(fn {target_id, target_links} ->
        target(target_id, target_links, traits, runs, boosts, multi_parents)
      end)
      |> Enum.reject(&(elem(&1, 0).bands == []))
      |> Enum.unzip()

    %{
      version: version,
      targets: targets,
      traits:
        places
        |> Enum.concat()
        |> Enum.group_by(fn {trait_id, _place} -> trait_id end, fn {_id, place} -> place end)
    }
  end

  defp database_time do
    %{rows: [[version]]} =
      Repo.query!("SELECT (extract(epoch FROM clock_timestamp()) * 1000000)::bigint")

    version
  end

  defp runs_by_band(now) do
    from(b in Bid,
      join: c in assoc(b, :campaign),
      as: :campaign,
      join: r in assoc(b, :media_run),
      join: p in assoc(r, :media_piece),
      left_join: ac in assoc(p, :ad_category),
      select: %{
        band_id: b.target_band_id,
        campaign_id: b.campaign_id,
        run_id: b.media_run_id,
        frequency: coalesce(r.frequency, 1),
        throttled?: coalesce(c.is_throttled, false),
        ptp?: coalesce(c.is_ptp, false),
        category_id: ac.category_id,
        category_row: ac.id
      }
    )
    |> CampaignFilters.live_now(now)
    |> Repo.all()
    |> Enum.group_by(& &1.band_id, fn row ->
      %{
        key: {row.campaign_id, row.run_id},
        frequency: row.frequency,
        throttled?: row.throttled?,
        capped_category: if(row.ptp?, do: category_key(row.category_id, row.category_row))
      }
    end)
  end

  @doc "Legacy rows share one category id, so each counts as its own category."
  def category_key("LEGACY", row_id), do: {:legacy, row_id}
  def category_key(category_id, _row_id), do: category_id

  defp boost_counts do
    from(a in ContentAudienceTarget,
      where: a.mode == :boost,
      group_by: a.target_id,
      select: {a.target_id, count(a.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp band_groups(band_ids, boosted_target_ids) do
    live_targets = from(tb in TargetBand, where: tb.id in ^band_ids, select: tb.target_id)

    from(tb in TargetBand,
      join: link in TargetBandTraitGroup,
      on: link.target_band_id == tb.id,
      join: g in TraitGroup,
      on: g.id == link.trait_group_id,
      where: tb.target_id in subquery(live_targets) or tb.target_id in ^boosted_target_ids,
      order_by: [asc: tb.id, asc: g.id],
      distinct: true,
      select: %{target_id: tb.target_id, band_id: tb.id, group_id: g.id, role: g.role}
    )
    |> Repo.all()
  end

  defp group_traits(group_ids) do
    from(gt in TraitGroupTrait,
      join: t in Trait,
      on: t.id == gt.trait_id,
      where: gt.trait_group_id in ^group_ids,
      select: %{
        group_id: gt.trait_group_id,
        id: t.id,
        parent_id: t.parent_trait_id,
        answer?: t.is_active == true and t.is_skipped_tag == false
      }
    )
    |> Repo.all()
    |> Enum.group_by(& &1.group_id)
  end

  defp multi_select_parents(traits) do
    parent_ids =
      for {_group, rows} <- traits,
          %{parent_id: id} when is_integer(id) <- rows,
          uniq: true,
          do: id

    from(t in Trait, where: t.id in ^parent_ids and t.input_type == "multi_select", select: t.id)
    |> Repo.all()
    |> MapSet.new()
  end

  defp target(target_id, links, traits, runs, boosts, multi_parents) do
    positions = links |> Enum.map(& &1.group_id) |> Enum.uniq() |> Enum.with_index() |> Map.new()

    memberships =
      for {group_id, position} <- positions, trait <- Map.get(traits, group_id, []) do
        {trait, position}
      end

    include_positions =
      for link <- links, link.role != "anti", into: MapSet.new(), do: positions[link.group_id]

    target = %{
      id: target_id,
      boosts: Map.get(boosts, target_id, 0),
      bands: bands(links, positions, traits, runs),
      answers: answers(memberships, include_positions, multi_parents)
    }

    {target, for({trait, position} <- memberships, do: {trait.id, {target_id, position}})}
  end

  # Same rules as `BandMatch` and `Targets.restrictiveness/1`: most restrictive
  # first, an empty include group matches nobody, an empty anti group is ignored
  # but still counts toward the order.
  defp bands(links, positions, traits, runs) do
    links
    |> Enum.group_by(& &1.band_id)
    |> Enum.sort_by(fn {band_id, _links} -> band_id end)
    |> Enum.map(fn {band_id, band_links} ->
      {anti, include} = Enum.split_with(band_links, &(&1.role == "anti"))
      filled? = &Map.has_key?(traits, &1.group_id)

      %{
        order: {length(include), length(anti)},
        matchable?: include != [] and Enum.all?(include, filled?),
        include: Enum.map(include, &positions[&1.group_id]),
        anti: anti |> Enum.filter(filled?) |> Enum.map(&positions[&1.group_id]),
        runs: Map.get(runs, band_id, [])
      }
    end)
    |> Enum.sort_by(& &1.order, :desc)
    |> Enum.filter(& &1.matchable?)
    |> Enum.map(&Map.take(&1, [:include, :anti, :runs]))
  end

  # Options that satisfy the same groups are the same answer to a matcher, so
  # one stands for all of them.
  defp answers(memberships, include_positions, multi_parents) do
    memberships
    |> Enum.filter(fn {trait, _position} -> trait.answer? and is_integer(trait.parent_id) end)
    |> Enum.group_by(fn {trait, _} -> {trait.parent_id, trait.id} end, fn {_, pos} -> pos end)
    |> Enum.filter(fn {_key, places} -> Enum.any?(places, &(&1 in include_positions)) end)
    |> Enum.group_by(fn {{parent_id, _id}, _} -> parent_id end, fn {_, p} -> Enum.sort(p) end)
    |> Map.new(fn {parent_id, options} ->
      {parent_id, %{multi?: parent_id in multi_parents, options: Enum.uniq(options)}}
    end)
  end
end
