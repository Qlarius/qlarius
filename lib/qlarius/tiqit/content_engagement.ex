defmodule Qlarius.Tiqit.ContentEngagement do
  @moduledoc """
  Records discovery actions and daily impression counters.

  All writes go through `record/1`, `record_impression/3`, or
  `record_purchase/4` so FK and `_ss` values are derived from the same
  loaded struct (or the same integer id) and cannot disagree.

  Engagement events never store `me_file_id`, `session_id`, or
  `matching_tags_snapshot`. Consumer anonymity beats click-to-purchase
  attribution; creator Insights stay aggregate.

  `target_band_id_ss IS NULL` is the organic discriminator. A deleted
  band reads as `target_band_id IS NULL AND target_band_id_ss IS NOT NULL`.
  """

  import Ecto.Query

  alias Qlarius.Accounts.Scope
  alias Qlarius.Repo
  alias Qlarius.Tiqit.{ContentAudiences, ContentEngagementEvent, ContentImpressionDaily}
  alias Qlarius.Tiqit.Arcade.{Catalog, ContentGroup, ContentPiece, Tiqit, TiqitClass}
  alias Qlarius.Creators.Creator
  alias Qlarius.Sponster.Campaigns.{Target, TargetBand}
  alias Qlarius.Wallets.LedgerEntry
  alias Qlarius.Wallets.LedgerHeader

  @doc """
  Writes one action event. `attrs` must include `:type` and `:surface`.
  Optional loaded structs: `:piece`, `:group`, `:catalog`, `:creator`,
  `:band`, `:target`, `:tiqit`, plus `:tier`, `:population_count`,
  `:boost_level`, `:rank_position`, and integer `:target_band_id` /
  `:target_id`.

  Identifying reader fields (`me_file_id`, `session_id`,
  `matching_tags_snapshot` / `:snapshot`) are intentionally ignored.
  """
  def record(attrs) when is_map(attrs) do
    piece = Map.get(attrs, :piece)
    group = Map.get(attrs, :group) || (piece && piece.content_group)
    catalog = Map.get(attrs, :catalog) || (group && group.catalog)
    creator = Map.get(attrs, :creator) || (catalog && catalog.creator)
    band = Map.get(attrs, :band)
    target = Map.get(attrs, :target) || (band && band.target)
    tiqit = Map.get(attrs, :tiqit)

    event_attrs =
      %{
        type: attrs.type,
        surface: attrs.surface,
        tier: Map.get(attrs, :tier),
        population_count: Map.get(attrs, :population_count),
        boost_level: Map.get(attrs, :boost_level),
        rank_position: Map.get(attrs, :rank_position)
      }
      |> put_id_pair(:target_band, band, Map.get(attrs, :target_band_id))
      |> put_id_pair(:target, target, Map.get(attrs, :target_id))
      |> put_id_pair(:content_piece, piece, nil)
      |> put_id_pair(:content_group, group, nil)
      |> put_id_pair(:catalog, catalog, nil)
      |> put_id_pair(:creator, creator, nil)
      |> put_id_pair(:tiqit, tiqit, nil)
      |> maybe_put_title(piece)
      |> maybe_put_creator_name(creator)

    %ContentEngagementEvent{}
    |> ContentEngagementEvent.changeset(event_attrs)
    |> Repo.insert()
    |> tap(fn
      {:ok, event} ->
        if event.type == :click and event.content_piece_id do
          bump_daily(event.content_piece_id, event.surface, event.target_band_id, :clicks)
        end

      _ ->
        :ok
    end)
  end

  def record_impression(piece, surface, band \\ nil)

  def record_impression(%ContentPiece{} = piece, surface, %TargetBand{id: id}) do
    bump_daily(piece.id, surface, id, :impressions)
    :ok
  end

  def record_impression(%ContentPiece{} = piece, surface, band_id) when is_integer(band_id) do
    bump_daily(piece.id, surface, band_id, :impressions)
    :ok
  end

  def record_impression(%ContentPiece{} = piece, surface, _) do
    bump_daily(piece.id, surface, nil, :impressions)
    :ok
  end

  @doc """
  Writes a `:tiqit_purchase` event. Explicit `:discovery_surface` /
  `:target_band_id` in `opts` are recorded when present; otherwise the
  surface falls back to `:direct`. No last-click lookup is performed.
  """
  def record_purchase(
        %Scope{} = _scope,
        %Tiqit{} = tiqit,
        %TiqitClass{} = tiqit_class,
        opts \\ []
      ) do
    piece = loaded(tiqit_class.content_piece)
    group = loaded(tiqit_class.content_group) || (piece && loaded(piece.content_group))
    catalog = loaded(tiqit_class.catalog) || (group && loaded(group.catalog))
    creator = catalog && loaded(catalog.creator)

    surface = Keyword.get(opts, :discovery_surface) || :direct

    record(%{
      type: :tiqit_purchase,
      surface: surface,
      piece: piece,
      group: group,
      catalog: catalog,
      creator: creator,
      tiqit: tiqit,
      target_band_id: Keyword.get(opts, :target_band_id)
    })
  end

  @doc """
  Safety net for account deletion: nulls any leftover identifying fields
  on engagement events for this MeFile. New events no longer store them;
  keep this until a later migration drops the columns.
  """
  def anonymize_for_me_file(me_file_id) do
    from(e in ContentEngagementEvent, where: e.me_file_id == ^me_file_id)
    |> Repo.update_all(set: [me_file_id: nil, matching_tags_snapshot: nil, session_id: nil])
  end

  def summary_for_creator(creator_id) do
    from(e in ContentEngagementEvent,
      where: e.creator_id_ss == ^creator_id,
      group_by: e.type,
      select: {e.type, count(e.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  def recommended_vs_organic(creator_id) do
    from(e in ContentEngagementEvent,
      where: e.creator_id_ss == ^creator_id,
      select: %{
        recommended: filter(count(e.id), not is_nil(e.target_band_id_ss)),
        organic: filter(count(e.id), is_nil(e.target_band_id_ss))
      }
    )
    |> Repo.one()
    |> case do
      nil -> %{recommended: 0, organic: 0}
      row -> row
    end
  end

  @doc """
  Aggregate funnel for a creator. Impressions and clicks come from the
  daily counters; purchases and revenue come from events and creator
  ledger credits (`meta_1 = "Tiqit Sale"`).
  """
  def funnel_for_creator(creator_id) do
    impression_row =
      from(d in ContentImpressionDaily,
        join: p in ContentPiece,
        on: p.id == d.content_piece_id,
        join: g in ContentGroup,
        on: g.id == p.content_group_id,
        join: c in Catalog,
        on: c.id == g.catalog_id,
        where: c.creator_id == ^creator_id,
        select: %{
          impressions: coalesce(sum(d.impressions), 0),
          clicks: coalesce(sum(d.clicks), 0)
        }
      )
      |> Repo.one()

    purchases =
      from(e in ContentEngagementEvent,
        where: e.creator_id_ss == ^creator_id and e.type == :tiqit_purchase,
        select: count(e.id)
      )
      |> Repo.one()

    revenue =
      from(e in LedgerEntry,
        join: h in LedgerHeader,
        on: h.id == e.ledger_header_id,
        where: h.creator_id == ^creator_id and e.meta_1 == "Tiqit Sale",
        select: coalesce(sum(e.amt), 0)
      )
      |> Repo.one()

    %{
      impressions: impression_row.impressions || 0,
      clicks: impression_row.clicks || 0,
      purchases: purchases || 0,
      revenue: revenue || Decimal.new(0)
    }
  end

  @doc """
  Creator-facing aggregate report. Never includes per-user rows.
  """
  def report_for_creator(creator_id) do
    audiences = ContentAudiences.list_audiences(creator_id)
    conversions = Map.new(per_audience_conversion(creator_id), &{&1.target_id, &1})

    audience_rows =
      Enum.map(audiences, fn audience ->
        row =
          Map.get(conversions, audience.id, %{
            clicks: 0,
            purchases: 0,
            conversion: Decimal.new(0)
          })

        %{
          target_id: audience.id,
          title: audience.title,
          reach: ContentAudiences.reach(audience),
          clicks: row.clicks,
          purchases: row.purchases,
          conversion: row.conversion
        }
      end)

    %{
      funnel: funnel_for_creator(creator_id),
      split: recommended_vs_organic(creator_id),
      audiences: audience_rows
    }
  end

  @doc """
  Per-audience conversion. Organic rows (`target_id_ss` nil) are omitted.
  """
  def per_audience_conversion(creator_id) do
    from(e in ContentEngagementEvent,
      left_join: t in Target,
      on: t.id == e.target_id,
      where: e.creator_id_ss == ^creator_id and not is_nil(e.target_id_ss),
      group_by: [e.target_id_ss, t.title],
      select: %{
        target_id: e.target_id_ss,
        title: t.title,
        clicks: filter(count(e.id), e.type == :click),
        purchases: filter(count(e.id), e.type == :tiqit_purchase)
      }
    )
    |> Repo.all()
    |> Enum.map(fn row ->
      title = row.title || "Audience ##{row.target_id}"
      rate = conversion_rate(row.purchases, row.clicks)
      Map.merge(row, %{title: title, conversion: rate})
    end)
  end

  def record_feed_impressions(%{picked: picked, more: more}) do
    Enum.each(picked, &record_card_impression(&1, :picked_for_you))
    Enum.each(more, &record_card_impression(&1, :more_from_creators))
    :ok
  end

  def record_discovery_click(_scope, attrs) when is_map(attrs) do
    record(Map.put(attrs, :type, :click))
  end

  def record_content_open(_scope, attrs) when is_map(attrs) do
    record(Map.put(attrs, :type, :content_open))
  end

  def record_preview_start(_scope, attrs) when is_map(attrs) do
    record(Map.put(attrs, :type, :preview_start))
  end

  defp record_card_impression(%{kind: :piece, item: piece, resolve: resolve}, surface) do
    record_impression(piece, surface, band_id_from(resolve))
  end

  # One write per card. A group card is a single impression — fanning out
  # to every episode made /arqade wait on thousands of sequential upserts.
  defp record_card_impression(%{kind: :group, item: group, resolve: resolve}, surface) do
    case representative_piece(group) do
      nil -> :ok
      piece -> record_impression(piece, surface, band_id_from(resolve))
    end
  end

  defp record_card_impression(_, _), do: :ok

  defp representative_piece(group) do
    (group.content_pieces || [])
    |> Enum.filter(&is_nil(&1.archived_at))
    |> Enum.max_by(&piece_recency/1, fn -> nil end)
  end

  defp piece_recency(%{date_published: %Date{} = date}), do: Date.to_gregorian_days(date)
  defp piece_recency(_), do: 0

  defp band_id_from(%{boost_match: %{band_id: id}}) when is_integer(id), do: id
  defp band_id_from(_), do: nil

  defp loaded(%Ecto.Association.NotLoaded{}), do: nil
  defp loaded(other), do: other

  defp conversion_rate(purchases, clicks) when clicks > 0 do
    Decimal.div(Decimal.new(purchases), Decimal.new(clicks))
  end

  defp conversion_rate(_, _), do: Decimal.new(0)

  defp put_id_pair(attrs, field, %{id: id}, _), do: put_pair(attrs, field, %{id: id})
  defp put_id_pair(attrs, field, _, id) when is_integer(id), do: put_pair(attrs, field, %{id: id})
  defp put_id_pair(attrs, _, _, _), do: attrs

  defp put_pair(attrs, field, %{id: id}) do
    attrs
    |> Map.put(:"#{field}_id", id)
    |> Map.put(:"#{field}_id_ss", id)
  end

  defp maybe_put_title(attrs, %ContentPiece{title: title}),
    do: Map.put(attrs, :content_piece_title_ss, title)

  defp maybe_put_title(attrs, _), do: attrs

  defp maybe_put_creator_name(attrs, %Creator{name: name}),
    do: Map.put(attrs, :creator_name_ss, name)

  defp maybe_put_creator_name(attrs, _), do: attrs

  defp bump_daily(piece_id, surface, band_id, field) do
    surface = to_string(surface)
    today = Date.utc_today()

    q =
      from(d in ContentImpressionDaily,
        where: d.date == ^today and d.content_piece_id == ^piece_id and d.surface == ^surface
      )

    q =
      if band_id do
        where(q, [d], d.target_band_id == ^band_id)
      else
        where(q, [d], is_nil(d.target_band_id))
      end

    case Repo.update_all(q, inc: [{field, 1}]) do
      {0, _} ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        Repo.insert(%ContentImpressionDaily{
          date: today,
          content_piece_id: piece_id,
          surface: surface,
          target_band_id: band_id,
          impressions: if(field == :impressions, do: 1, else: 0),
          clicks: if(field == :clicks, do: 1, else: 0),
          inserted_at: now
        })

      _ ->
        :ok
    end
  end
end
