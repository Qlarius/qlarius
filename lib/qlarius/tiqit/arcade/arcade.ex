defmodule Qlarius.Tiqit.Arcade.Arcade do
  import Ecto.Query

  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.Accounts.Scope
  alias Qlarius.System
  alias Qlarius.Tiqit.Arcade.Catalog
  alias Qlarius.Tiqit.Arcade.ConsumerCreatorUndoCount
  alias Qlarius.Tiqit.Arcade.ContentGroup
  alias Qlarius.Tiqit.Arcade.ContentPiece
  alias Qlarius.Tiqit.Arcade.Tiqit
  alias Qlarius.Tiqit.Arcade.TiqitClass
  alias Qlarius.Tiqit.ContentAudiences
  alias Qlarius.Tiqit.ContentEngagement
  alias Qlarius.Tiqit.PlaybackPositions
  alias Qlarius.Accounts.SignupEvents
  alias Qlarius.Wallets
  alias Qlarius.Wallets.LedgerEntry
  alias Qlarius.Wallets.LedgerHeader
  alias Qlarius.Wallets.MeFileStatsBroadcaster
  alias Qlarius.Repo

  # Anonymous viewers (e.g. the arqade iframe rendered inside a
  # qlinkin.bio Qlink page) can reach this path without a scope or
  # with a scope whose user hasn't been populated. Treat both as
  # "no valid tiqit" rather than crashing; the calling template is
  # responsible for surfacing a sign-in CTA.
  def get_valid_tiqit(nil, %ContentPiece{}), do: nil
  def get_valid_tiqit(%Scope{user: nil}, %ContentPiece{}), do: nil

  def get_valid_tiqit(%Scope{} = scope, %ContentPiece{} = piece) do
    now = DateTime.utc_now()

    piece = Repo.preload(piece, :content_group)
    catalog_id = piece.content_group.catalog_id
    group_id = piece.content_group_id
    allow_group? = not piece.exclude_from_group_access
    allow_catalog? = not piece.exclude_from_catalog_access

    query =
      from t in Tiqit,
        join: u in assoc(t, :user),
        where: u.id == ^scope.user.id,
        where: is_nil(t.expires_at) or t.expires_at > ^now,
        where:
          t.content_piece_id == ^piece.id or
            (^allow_group? and t.content_group_id == ^group_id) or
            (^allow_catalog? and t.catalog_id == ^catalog_id),
        limit: 1

    Repo.one(query)
  end

  @doc """
  Returns a valid non-expired catalog-level tiqit for `catalog_id`, if any.
  Used by the Tiqit Pass widget (General Admission).
  """
  def get_valid_catalog_tiqit(nil, _catalog_id), do: nil
  def get_valid_catalog_tiqit(%Scope{user: nil}, _catalog_id), do: nil

  def get_valid_catalog_tiqit(%Scope{} = scope, catalog_id) when is_integer(catalog_id) do
    now = DateTime.utc_now()

    Repo.one(
      from t in Tiqit,
        join: u in assoc(t, :user),
        where: u.id == ^scope.user.id,
        where: is_nil(t.expires_at) or t.expires_at > ^now,
        where: t.catalog_id == ^catalog_id,
        where: is_nil(t.content_piece_id),
        where: is_nil(t.content_group_id),
        order_by: [desc: t.expires_at],
        limit: 1,
        preload: [:tiqit_class, :catalog]
    )
  end

  def has_valid_catalog_tiqit?(scope, catalog_id),
    do: !!get_valid_catalog_tiqit(scope, catalog_id)

  @doc """
  Active catalog-scoped tiqit classes the user holds for this catalog
  (for upgrade-only purchasability checks on the Pass widget).
  """
  def active_catalog_tiqit_classes(nil, _catalog_id), do: []
  def active_catalog_tiqit_classes(%Scope{user: nil}, _catalog_id), do: []

  def active_catalog_tiqit_classes(%Scope{} = scope, catalog_id) when is_integer(catalog_id) do
    now = DateTime.utc_now()

    from(t in Tiqit,
      join: u in assoc(t, :user),
      where: u.id == ^scope.user.id,
      where: is_nil(t.expires_at) or t.expires_at > ^now,
      where: t.catalog_id == ^catalog_id,
      where: is_nil(t.content_piece_id),
      where: is_nil(t.content_group_id)
    )
    |> Repo.all()
    |> Enum.map(&Tiqit.entitlement_class/1)
    |> Enum.uniq_by(&entitlement_class_key/1)
  end

  @doc """
  Returns active `TiqitClass` records the user currently holds valid
  non-expired tiqits for within this piece's scope (piece, group, or catalog),
  respecting exclude-from-access flags on the piece.
  """
  def active_tiqit_classes(nil, %ContentPiece{}), do: []
  def active_tiqit_classes(%Scope{user: nil}, %ContentPiece{}), do: []

  def active_tiqit_classes(%Scope{} = scope, %ContentPiece{} = piece) do
    now = DateTime.utc_now()
    piece = Repo.preload(piece, :content_group)
    catalog_id = piece.content_group.catalog_id
    group_id = piece.content_group_id
    allow_group? = not piece.exclude_from_group_access
    allow_catalog? = not piece.exclude_from_catalog_access

    from(t in Tiqit,
      join: u in assoc(t, :user),
      where: u.id == ^scope.user.id,
      where: is_nil(t.expires_at) or t.expires_at > ^now,
      where:
        t.content_piece_id == ^piece.id or
          (^allow_group? and t.content_group_id == ^group_id) or
          (^allow_catalog? and t.catalog_id == ^catalog_id)
    )
    |> Repo.all()
    |> Enum.map(&Tiqit.entitlement_class/1)
    |> Enum.uniq_by(&entitlement_class_key/1)
  end

  @doc """
  Returns a `MapSet` of `tiqit_class.id`s the user currently holds valid
  non-expired tiqits for within this piece's scope (piece, group, or catalog).
  """
  def active_tiqit_class_ids(scope, piece) do
    scope
    |> active_tiqit_classes(piece)
    |> Enum.map(& &1.id)
    |> MapSet.new()
  end

  @doc """
  True when `candidate` may be purchased while `active_classes` are held.
  Blocks the exact active class and any option that is lower in access scope,
  duration, or price than an active tiqit (upgrades only).
  """
  def tiqit_class_purchasable?(_candidate, []), do: true

  def tiqit_class_purchasable?(candidate, active_classes) when is_list(active_classes) do
    Enum.all?(active_classes, fn active ->
      not downgrade_relative_to_active?(candidate, active)
    end)
  end

  @doc false
  def tiqit_class_scope_level(%TiqitClass{content_piece_id: id}) when not is_nil(id), do: 1

  def tiqit_class_scope_level(%TiqitClass{content_group_id: id}) when not is_nil(id), do: 2

  def tiqit_class_scope_level(%TiqitClass{
        catalog_id: id,
        content_piece_id: nil,
        content_group_id: nil
      })
      when not is_nil(id),
      do: 3

  def tiqit_class_scope_level(_), do: 0

  @doc false
  def tiqit_class_duration_rank(%TiqitClass{duration_hours: nil}), do: 999_999_999

  def tiqit_class_duration_rank(%TiqitClass{duration_hours: hours}) when is_integer(hours),
    do: hours

  defp downgrade_relative_to_active?(%TiqitClass{id: id}, %TiqitClass{id: id}), do: true

  defp downgrade_relative_to_active?(candidate, active) do
    candidate_scope = tiqit_class_scope_level(candidate)
    active_scope = tiqit_class_scope_level(active)

    cond do
      candidate_scope < active_scope ->
        true

      candidate_scope > active_scope ->
        false

      tiqit_class_duration_rank(candidate) < tiqit_class_duration_rank(active) ->
        true

      Decimal.compare(candidate.price, active.price) == :lt ->
        true

      true ->
        false
    end
  end

  def has_valid_tiqit?(nil, %ContentPiece{}), do: false
  def has_valid_tiqit?(%Scope{user: nil}, %ContentPiece{}), do: false

  def has_valid_tiqit?(%Scope{} = scope, %ContentPiece{} = piece) do
    !!get_valid_tiqit(scope, piece)
  end

  @doc """
  Batched valid-tiqit lookup for the episode list. Returns a map of
  `content_piece.id => %Tiqit{}` for pieces the user can currently
  access within `group`'s scope (piece-, group-, or catalog-level).

  When a piece matches more than one scope, the most specific tiqit
  wins (piece, then group, then catalog).

  Respects `exclude_from_group_access` / `exclude_from_catalog_access`
  on each piece when applying broad (group/catalog) tiqits.

  Anon viewers (`nil` or `%Scope{user: nil}`) get an empty map and no
  query runs.
  """
  def valid_tiqits_by_piece_id(nil, %ContentGroup{}, _pieces), do: %{}
  def valid_tiqits_by_piece_id(%Scope{user: nil}, %ContentGroup{}, _pieces), do: %{}

  def valid_tiqits_by_piece_id(
        %Scope{} = scope,
        %ContentGroup{id: group_id, catalog_id: catalog_id},
        pieces
      )
      when is_list(pieces) do
    now = DateTime.utc_now()
    user_id = scope.user.id
    piece_ids = Enum.map(pieces, & &1.id)

    group_tiqit = latest_valid_group_tiqit(user_id, now, group_id)
    catalog_tiqit = latest_valid_catalog_tiqit(user_id, now, catalog_id)
    piece_tiqits = piece_level_valid_tiqits(piece_ids, user_id, now)

    Enum.reduce(pieces, %{}, fn piece, acc ->
      tiqit =
        Map.get(piece_tiqits, piece.id) ||
          (not piece.exclude_from_group_access && group_tiqit) ||
          (not piece.exclude_from_catalog_access && catalog_tiqit) ||
          nil

      if tiqit, do: Map.put(acc, piece.id, tiqit), else: acc
    end)
  end

  @doc """
  `MapSet` of piece ids from `valid_tiqits_by_piece_id/3`.
  """
  def valid_piece_ids_for_group(scope, group, pieces) do
    scope
    |> valid_tiqits_by_piece_id(group, pieces)
    |> Map.keys()
    |> MapSet.new()
  end

  defp latest_valid_group_tiqit(user_id, now, group_id) do
    Repo.one(
      from t in Tiqit,
        join: u in assoc(t, :user),
        where: u.id == ^user_id,
        where: is_nil(t.expires_at) or t.expires_at > ^now,
        where: t.content_group_id == ^group_id,
        order_by: [desc: t.expires_at],
        limit: 1
    )
  end

  defp latest_valid_catalog_tiqit(user_id, now, catalog_id) do
    Repo.one(
      from t in Tiqit,
        join: u in assoc(t, :user),
        where: u.id == ^user_id,
        where: is_nil(t.expires_at) or t.expires_at > ^now,
        where: t.catalog_id == ^catalog_id,
        where: is_nil(t.content_piece_id),
        where: is_nil(t.content_group_id),
        order_by: [desc: t.expires_at],
        limit: 1
    )
  end

  defp piece_level_valid_tiqits([], _user_id, _now), do: %{}

  defp piece_level_valid_tiqits(piece_ids, user_id, now) do
    from(t in Tiqit,
      join: u in assoc(t, :user),
      where: u.id == ^user_id,
      where: is_nil(t.expires_at) or t.expires_at > ^now,
      where: t.content_piece_id in ^piece_ids,
      order_by: [desc: t.expires_at],
      select: {t.content_piece_id, t}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {piece_id, tiqit}, acc ->
      Map.put_new(acc, piece_id, tiqit)
    end)
  end

  defp entitlement_class_key(%TiqitClass{id: id}) when not is_nil(id), do: {:id, id}

  defp entitlement_class_key(%TiqitClass{} = class) do
    {:snapshot, class.content_piece_id, class.content_group_id, class.catalog_id,
     class.duration_hours, class.price}
  end

  def list_content_groups do
    Repo.all(from g in ContentGroup, order_by: [asc: g.title])
  end

  def get_content_group!(id) do
    pieces_query =
      from p in ContentPiece,
        where: is_nil(p.archived_at),
        order_by: [asc: p.display_order, asc: p.inserted_at, asc: p.id]

    ContentGroup
    |> Repo.get!(id)
    |> Repo.preload([
      :tiqit_classes,
      catalog: [:tiqit_classes, :creator, :content_groups],
      content_pieces: {pieces_query, :tiqit_classes}
    ])
  end

  @doc """
  Count of non-archived `ContentPiece`s across all groups in a catalog.
  One aggregate query — used by the catalog-scope purchase description
  copy in place of preloading every group's pieces.
  """
  def active_piece_count_for_catalog(%Catalog{id: catalog_id}),
    do: active_piece_count_for_catalog(catalog_id)

  def active_piece_count_for_catalog(catalog_id) when is_integer(catalog_id) do
    Repo.one(
      from p in ContentPiece,
        join: g in assoc(p, :content_group),
        where: g.catalog_id == ^catalog_id and is_nil(p.archived_at),
        select: count(p.id)
    ) || 0
  end

  def list_pieces_in_content_group(%ContentGroup{} = group) do
    Repo.all(
      from c in ContentPiece,
        where: c.group_id == ^group.id,
        order_by: [desc: c.inserted_at],
        limit: 5,
        preload: [
          tiqit_classes: ^from(t in TiqitClass, order_by: [asc: t.duration_hours, asc: t.id])
        ]
    )
  end

  def get_tiqit_class_for_piece!(class_id, %ContentPiece{} = piece, %ContentGroup{} = group) do
    class = TiqitClass |> Repo.get!(class_id)

    # for security, validate the tiqit belongs to a piece/group/catalog
    # in the current arcade
    classes = piece.tiqit_classes ++ group.tiqit_classes ++ group.catalog.tiqit_classes

    id = if is_binary(class_id), do: String.to_integer(class_id), else: class_id

    if Enum.find(classes, &(&1.id == id)) do
      class
    else
      raise "invalid tiqit class"
    end
  end

  def get_tiqit_class_for_catalog!(class_id, %Catalog{} = catalog) do
    class = TiqitClass |> Repo.get!(class_id)
    id = if is_binary(class_id), do: String.to_integer(class_id), else: class_id

    if class.catalog_id == catalog.id and is_nil(class.content_piece_id) and
         is_nil(class.content_group_id) and Enum.any?(catalog.tiqit_classes, &(&1.id == id)) do
      class
    else
      raise "invalid tiqit class"
    end
  end

  def get_catalog!(id) do
    Catalog
    |> Repo.get!(id)
    |> Repo.preload([
      :creator,
      tiqit_classes: from(t in TiqitClass, order_by: [asc: t.duration_hours, asc: t.id]),
      content_groups: :content_pieces
    ])
  end

  # TODO use Creators.get_content_piece! instead? ... maybe
  def get_content_piece!(id) do
    ContentPiece |> Repo.get!(id) |> Repo.preload(content_group: :catalog, tiqit_classes: [])
  end

  def create_content(attrs \\ %{}) do
    %ContentPiece{}
    |> ContentPiece.changeset(attrs)
    |> Repo.insert()
  end

  def update_content(%ContentPiece{} = content, attrs) do
    content
    |> ContentPiece.changeset(attrs)
    |> Repo.update()
  end

  def change_content(%ContentPiece{} = content, attrs \\ %{}) do
    ContentPiece.changeset(content, attrs)
  end

  # Added missing function that was being called from TiqitController
  def list_user_tiqits(user) do
    Repo.all(
      from t in Tiqit,
        join: u in assoc(t, :user),
        where: u.id == ^user.id,
        order_by: [desc: t.purchased_at],
        preload: [:tiqit_class, :content_piece, :content_group, :catalog]
    )
  end

  def purchase_tiqit(%Scope{} = scope, %TiqitClass{} = tiqit_class, opts \\ []) do
    case Repo.transaction(fn ->
           me_file = scope.user.me_file
           Repo.query!("SELECT pg_advisory_xact_lock($1::bigint)", [me_file.id])

           case active_class_tiqit(me_file.id, tiqit_class.id) do
             %Tiqit{} ->
               :replay

             nil ->
               case purchase_tiqit_txn(scope, tiqit_class, opts) do
                 {:ok, result} -> {:created, result}
                 {:error, reason} -> Repo.rollback(reason)
               end
           end
         end) do
      {:ok, :replay} ->
        :ok

      {:ok, {:created, %{tiqit: tiqit}}} ->
        SignupEvents.task_completed("tiqit", "tiqit-#{tiqit.id}")
        :ok

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp active_class_tiqit(me_file_id, class_id) do
    now = DateTime.utc_now()

    Repo.one(
      from t in Tiqit,
        where: t.me_file_id == ^me_file_id and t.tiqit_class_id == ^class_id,
        where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
        where: is_nil(t.expires_at) or t.expires_at > ^now,
        limit: 1
    )
  end

  @doc """
  Runs the Tiqit purchase inside the CALLER's transaction and returns the
  created tiqit plus the consumer debit and creator credit ledger entries.

  Use `purchase_tiqit/3` for the standalone (self-transaction) version.

  Opts:
    * `:tiqit_up_credit` - Tiqit Up discount applied (default `0`).
    * `:refund_locked` - when `true`, the created tiqit gets `refund_locked_at`
      set immediately so `undo_available?/1` blocks refund/undo (used for
      claimed gifts).

  Returns `{:ok, %{tiqit: tiqit, debit_entry: entry, creator_entry: entry | nil}}`.
  """
  def purchase_tiqit_txn(%Scope{} = scope, %TiqitClass{} = tiqit_class, opts \\ []) do
    %{user: user} = scope
    tiqit_up_credit = Keyword.get(opts, :tiqit_up_credit, Decimal.new(0))
    refund_locked? = Keyword.get(opts, :refund_locked, false)
    purchased_at = DateTime.utc_now()

    tiqit_class =
      Repo.preload(tiqit_class, [
        :content_piece,
        :content_group,
        :catalog,
        content_piece: [content_group: [catalog: [:creator, :recipient]]],
        content_group: [catalog: [:creator, :recipient]],
        catalog: [:creator, :recipient]
      ])

    expires_at =
      if tiqit_class.duration_hours do
        DateTime.add(purchased_at, tiqit_class.duration_hours, :hour)
      end

    has_credit = Decimal.compare(tiqit_up_credit, Decimal.new(0)) == :gt
    net_price = Decimal.max(Decimal.new("0"), Decimal.sub(tiqit_class.price, tiqit_up_credit))

    me_file = %MeFile{} = user.me_file

    tiqit_attrs =
      tiqit_class
      |> Tiqit.snapshot_attrs()
      |> Map.merge(%{purchased_at: purchased_at, expires_at: expires_at})
      |> maybe_put_refund_locked(refund_locked?, purchased_at)

    {:ok, tiqit} =
      %Tiqit{me_file: me_file, tiqit_class: tiqit_class}
      |> Tiqit.changeset(tiqit_attrs)
      |> Repo.insert()

    duration_label = format_duration(tiqit_class.duration_hours)
    content_title = tiqit_content_title(tiqit_class)
    creator = tiqit_class_creator(tiqit_class)
    creator_name_caps = if creator, do: String.upcase(creator.name), else: "UNKNOWN"

    consumer_meta = if has_credit, do: "Tiqit Up", else: "Tiqit Purchase"

    debit_result =
      if Decimal.compare(net_price, Decimal.new("0")) == :gt do
        Wallets.authorize_and_debit_purchase(me_file, net_price, %{
          description: creator_name_caps,
          meta_1: consumer_meta,
          tiqit_id: tiqit.id
        })
      else
        {:ok, %{entry: nil}}
      end

    case debit_result do
      {:error, reason} ->
        {:error, reason}

      {:ok, %{entry: debit_entry}} ->
        creator_entry =
          if creator && Decimal.compare(net_price, Decimal.new("0")) == :gt do
            ledger = sale_ledger(tiqit_class_catalog(tiqit_class), creator)

            creator_desc =
              if has_credit,
                do:
                  "Tiqit Up sale: #{content_title} (#{duration_label}) -- $#{tiqit_up_credit} credited to consumer",
                else: "Tiqit sale: #{content_title} (#{duration_label})"

            %{entry: entry} =
              Wallets.apply_credit!(ledger, net_price, %{
                description: creator_desc,
                meta_1: "Tiqit Sale",
                tiqit_id: tiqit.id
              })

            entry
          end

        if has_credit do
          lock_tiqit_up_contributors(user, tiqit_class, purchased_at)
        end

        maybe_record_purchase(scope, tiqit, tiqit_class, opts)

        {:ok, %{tiqit: tiqit, debit_entry: debit_entry, creator_entry: creator_entry}}
    end
  end

  defp maybe_record_purchase(scope, tiqit, tiqit_class, opts) do
    ContentEngagement.record_purchase(scope, tiqit, tiqit_class, opts)
  rescue
    _ -> :ok
  catch
    kind, _ when kind in [:error, :exit, :throw] -> :ok
  end

  defp maybe_put_refund_locked(attrs, true, now), do: Map.put(attrs, :refund_locked_at, now)
  defp maybe_put_refund_locked(attrs, false, _now), do: attrs

  # When a TiqitUp discount is applied, the tiqits that contributed to the
  # discount become ineligible for refund. Otherwise the consumer could
  # double-dip: get the discount then refund the contributing tiqits.
  defp lock_tiqit_up_contributors(user, %TiqitClass{} = tc, now) do
    contributing_query =
      cond do
        tc.content_group_id ->
          from(t in Tiqit,
            join: u in assoc(t, :user),
            where: u.id == ^user.id,
            where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
            where: is_nil(t.expires_at) or t.expires_at > ^now,
            where: is_nil(t.refund_locked_at),
            where:
              t.content_piece_id in subquery(
                from(cp in ContentPiece,
                  where: cp.content_group_id == ^tc.content_group_id,
                  select: cp.id
                )
              )
          )

        tc.catalog_id ->
          group_ids =
            from(cg in ContentGroup, where: cg.catalog_id == ^tc.catalog_id, select: cg.id)

          piece_ids =
            from(cp in ContentPiece,
              where: cp.content_group_id in subquery(group_ids),
              select: cp.id
            )

          from(t in Tiqit,
            join: u in assoc(t, :user),
            where: u.id == ^user.id,
            where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
            where: is_nil(t.expires_at) or t.expires_at > ^now,
            where: is_nil(t.refund_locked_at),
            where:
              t.content_piece_id in subquery(piece_ids) or
                t.content_group_id in subquery(group_ids)
          )

        true ->
          nil
      end

    if contributing_query do
      Repo.update_all(contributing_query, set: [refund_locked_at: now])
    end
  end

  defp tiqit_class_creator(%TiqitClass{} = tc) do
    cond do
      tc.content_piece && tc.content_piece.content_group ->
        tc.content_piece.content_group.catalog.creator

      tc.content_group && tc.content_group.catalog ->
        tc.content_group.catalog.creator

      tc.catalog ->
        tc.catalog.creator

      true ->
        nil
    end
  end

  defp tiqit_content_title(%TiqitClass{} = tc) do
    cond do
      tc.content_piece -> tc.content_piece.title
      tc.content_group -> tc.content_group.title
      tc.catalog -> tc.catalog.name
      true -> "Unknown"
    end
  end

  defp format_duration(nil), do: "lifetime"
  defp format_duration(hours) when hours < 24, do: "#{hours}h"
  defp format_duration(24), do: "24h"
  defp format_duration(hours) when rem(hours, 24) == 0, do: "#{div(hours, 24)} days"
  defp format_duration(hours), do: "#{hours}h"

  def write_default_catalog_tiqit_classes(%Catalog{} = catalog) do
    default_tiqit_class_grid()
    |> Enum.each(fn duration_map ->
      [{duration, prices}] = Map.to_list(duration_map)
      upsert_tiqit_class(duration, prices.catalog, catalog_id: catalog.id)
    end)
  end

  def write_default_group_tiqit_classes(%ContentGroup{} = group) do
    default_tiqit_class_grid()
    |> Enum.each(fn duration_map ->
      [{duration, prices}] = Map.to_list(duration_map)
      upsert_tiqit_class(duration, prices.group, content_group_id: group.id)
    end)
  end

  @doc """
  Writes piece-scoped Tiqit classes onto a piece or every active piece in a group.

  Returns `{:ok, kept_duration_hours}`. Extra durations are deleted even when
  they have been purchased; those tiqits keep a snapshot of price, duration,
  and scope, and `tiqit_class_id` is nilified.

  Opts:
    * `:mode` - `:overwrite` (default) upserts matching durations and deletes
      classes whose duration is not in the submitted grid. `:fill_in` inserts
      missing durations only and never deletes.
    * `:classes` - list of `%{duration_hours:, price:}`. Defaults to
      `default_piece_tiqit_class_specs/0`.
  """
  def write_default_piece_tiqit_classes(target, opts \\ [])

  def write_default_piece_tiqit_classes(%ContentPiece{} = piece, opts) when is_list(opts) do
    {:ok,
     piece
     |> apply_piece_default_tiqit_classes(opts)
     |> Enum.uniq()
     |> Enum.sort()}
  end

  def write_default_piece_tiqit_classes(%ContentGroup{} = group, opts) when is_list(opts) do
    group = Repo.preload(group, content_pieces: :tiqit_classes)

    kept =
      group.content_pieces
      |> ContentGroup.active_content_pieces()
      |> Enum.flat_map(&apply_piece_default_tiqit_classes(&1, opts))
      |> Enum.uniq()
      |> Enum.sort()

    {:ok, kept}
  end

  def default_piece_tiqit_class_specs do
    default_tiqit_class_grid()
    |> Enum.map(fn duration_map ->
      [{duration, prices}] = Map.to_list(duration_map)

      %{
        duration_hours: duration,
        price: prices.piece |> to_string() |> Decimal.new()
      }
    end)
  end

  defp apply_piece_default_tiqit_classes(%ContentPiece{} = piece, opts) do
    mode = Keyword.get(opts, :mode, :overwrite)

    unless mode in [:overwrite, :fill_in] do
      raise ArgumentError, "expected :mode to be :overwrite or :fill_in, got: #{inspect(mode)}"
    end

    specs = Keyword.get(opts, :classes) || default_piece_tiqit_class_specs()

    Enum.each(specs, fn spec ->
      duration = Map.fetch!(spec, :duration_hours)
      price = Map.fetch!(spec, :price)

      case Repo.get_by(TiqitClass, duration_hours: duration, content_piece_id: piece.id) do
        nil ->
          upsert_tiqit_class(duration, price, content_piece_id: piece.id)

        _existing when mode == :fill_in ->
          :ok

        existing ->
          existing
          |> TiqitClass.changeset(%{price: price})
          |> Repo.update!()
      end
    end)

    if mode == :overwrite and specs != [] do
      keep_durations = MapSet.new(specs, &Map.fetch!(&1, :duration_hours))

      from(tc in TiqitClass, where: tc.content_piece_id == ^piece.id)
      |> Repo.all()
      |> Enum.reject(&MapSet.member?(keep_durations, &1.duration_hours))
      |> Enum.each(&Repo.delete!/1)

      []
    else
      []
    end
  end

  # Helper function to upsert (insert or update) tiqit classes
  defp upsert_tiqit_class(duration_hours, price, query_params) do
    case Repo.get_by(TiqitClass, [duration_hours: duration_hours] ++ query_params) do
      nil ->
        # Create new tiqit class
        struct(TiqitClass, [duration_hours: duration_hours, price: price] ++ query_params)
        |> Repo.insert!()

      existing_class ->
        # Update existing tiqit class price
        existing_class
        |> TiqitClass.changeset(%{price: price})
        |> Repo.update!()
    end
  end

  # --- Tiqit Up credit ---

  def calculate_tiqit_up_credit(%Scope{user: user}, %ContentGroup{} = group) do
    {credit, _count} = calculate_tiqit_up_credit_with_count(%Scope{user: user}, group)
    credit
  end

  def calculate_tiqit_up_credit(%Scope{user: user}, %Catalog{} = catalog) do
    {credit, _count} = calculate_tiqit_up_credit_with_count(%Scope{user: user}, catalog)
    credit
  end

  def calculate_tiqit_up_credit_with_count(%Scope{user: user}, %ContentGroup{} = group) do
    group = Repo.preload(group, catalog: [])
    catalog = group.catalog

    if catalog.tiqit_up_enabled do
      now = DateTime.utc_now()

      from(t in Tiqit,
        join: u in assoc(t, :user),
        where: u.id == ^user.id,
        where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
        where: is_nil(t.expires_at) or t.expires_at > ^now,
        where:
          t.content_piece_id in subquery(
            from cp in ContentPiece,
              where: cp.content_group_id == ^group.id,
              select: cp.id
          ),
        select: {sum(t.price), count(t.id)}
      )
      |> Repo.one()
      |> case do
        {nil, 0} -> {Decimal.new(0), 0}
        {total, count} -> {total, count}
      end
    else
      {Decimal.new(0), 0}
    end
  end

  def calculate_tiqit_up_credit_with_count(%Scope{user: user}, %Catalog{} = catalog) do
    if catalog.tiqit_up_enabled do
      now = DateTime.utc_now()

      group_ids =
        from(cg in ContentGroup, where: cg.catalog_id == ^catalog.id, select: cg.id)

      piece_ids =
        from(cp in ContentPiece, where: cp.content_group_id in subquery(group_ids), select: cp.id)

      from(t in Tiqit,
        join: u in assoc(t, :user),
        where: u.id == ^user.id,
        where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
        where: is_nil(t.expires_at) or t.expires_at > ^now,
        where:
          t.content_piece_id in subquery(piece_ids) or
            t.content_group_id in subquery(group_ids),
        select: {sum(t.price), count(t.id)}
      )
      |> Repo.one()
      |> case do
        {nil, 0} -> {Decimal.new(0), 0}
        {total, count} -> {total, count}
      end
    else
      {Decimal.new(0), 0}
    end
  end

  def check_tiqit_up_nudge(%Scope{} = scope, %ContentGroup{} = group) do
    group = Repo.preload(group, [:tiqit_classes, catalog: []])
    catalog = group.catalog

    if catalog.tiqit_up_enabled and Enum.any?(group.tiqit_classes) do
      credit = calculate_tiqit_up_credit(scope, group)
      cheapest_group_price = group.tiqit_classes |> Enum.map(& &1.price) |> Enum.min()

      if Decimal.compare(credit, cheapest_group_price) != :lt do
        {:nudge, credit, cheapest_group_price}
      else
        :no_nudge
      end
    else
      :no_nudge
    end
  end

  # --- Tiqit state helpers ---

  def tiqit_status(%Tiqit{} = tiqit) do
    now = DateTime.utc_now()

    cond do
      tiqit.undone_at != nil -> :undone
      tiqit.disconnected_at != nil -> :fleeted
      expired?(tiqit, now) -> :expired
      true -> :active
    end
  end

  defp expired?(%Tiqit{expires_at: nil}, _now), do: false
  defp expired?(%Tiqit{expires_at: expires_at}, now), do: DateTime.compare(expires_at, now) != :gt

  def time_remaining(%Tiqit{expires_at: nil}), do: :lifetime

  def time_remaining(%Tiqit{expires_at: expires_at}) do
    diff = DateTime.diff(expires_at, DateTime.utc_now(), :second)
    if diff > 0, do: diff, else: 0
  end

  def time_until_fleet(%Tiqit{expires_at: nil}, _fleet_after_hours), do: :never

  def time_until_fleet(%Tiqit{} = tiqit, fleet_after_hours) do
    fleet_at = DateTime.add(tiqit.expires_at, fleet_after_hours, :hour)
    diff = DateTime.diff(fleet_at, DateTime.utc_now(), :second)
    if diff > 0, do: diff, else: 0
  end

  @doc """
  True when the tiqit was purchased at $0.00 (no refund applies).
  """
  def free_tiqit?(%Tiqit{price: price}) when not is_nil(price) do
    Decimal.compare(price, Decimal.new(0)) != :gt
  end

  def free_tiqit?(_), do: false

  def undo_available?(%Tiqit{} = tiqit) do
    undo_window = System.get_global_variable_int("tiqit_undo_window_hours", 2)
    deadline = DateTime.add(tiqit.purchased_at, undo_window, :hour)

    is_nil(tiqit.undone_at) and
      is_nil(tiqit.disconnected_at) and
      is_nil(tiqit.refund_locked_at) and
      not is_nil(tiqit.me_file_id) and
      not free_tiqit?(tiqit) and
      DateTime.compare(DateTime.utc_now(), deadline) == :lt
  end

  def get_undo_context(%Scope{user: user}, %Tiqit{} = tiqit) do
    tiqit = preload_tiqit_content(tiqit)

    creator = tiqit_entitlement_creator(tiqit)
    catalog = tiqit_entitlement_catalog(tiqit)
    undo_limit = if catalog, do: catalog.tiqit_undo_limit

    undos_used =
      if creator && undo_limit, do: get_undo_count(user.me_file.id, creator.id), else: 0

    undos_remaining = if undo_limit, do: undo_limit - undos_used

    %{
      tiqit_id: tiqit.id,
      creator_name: if(creator, do: creator.name, else: "Unknown"),
      undo_limit: undo_limit,
      undos_used: undos_used,
      undos_remaining: undos_remaining,
      limited?: undo_limit != nil
    }
  end

  # --- Query functions ---

  def count_active_tiqits(%{id: user_id}) when is_integer(user_id) do
    now = DateTime.utc_now()

    from(t in Tiqit,
      join: u in assoc(t, :user),
      where: u.id == ^user_id,
      where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
      where: is_nil(t.expires_at) or t.expires_at > ^now
    )
    |> Repo.aggregate(:count)
  end

  def count_active_tiqits(%Scope{user: user}) do
    now = DateTime.utc_now()

    from(t in Tiqit,
      join: u in assoc(t, :user),
      where: u.id == ^user.id,
      where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
      where: is_nil(t.expires_at) or t.expires_at > ^now
    )
    |> Repo.aggregate(:count)
  end

  def count_expired_tiqits(%Scope{user: user}) do
    now = DateTime.utc_now()

    from(t in Tiqit,
      join: u in assoc(t, :user),
      where: u.id == ^user.id,
      where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
      where: not is_nil(t.expires_at) and t.expires_at <= ^now
    )
    |> Repo.aggregate(:count)
  end

  def count_fleeting_tiqits(%Scope{user: user}) do
    now = DateTime.utc_now()

    from(t in Tiqit,
      join: u in assoc(t, :user),
      where: u.id == ^user.id,
      where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
      where: not is_nil(t.expires_at) and t.expires_at <= ^now,
      where: t.preserved == false
    )
    |> Repo.aggregate(:count)
  end

  def count_preserved_tiqits(%Scope{user: user}) do
    from(t in Tiqit,
      join: u in assoc(t, :user),
      where: u.id == ^user.id,
      where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
      where: t.preserved == true
    )
    |> Repo.aggregate(:count)
  end

  def count_total_purchases(%Scope{user: user}) do
    me_file = user.me_file
    ledger_header = Repo.get_by(LedgerHeader, me_file_id: me_file.id)

    if ledger_header do
      from(e in LedgerEntry,
        where: e.ledger_header_id == ^ledger_header.id,
        where: e.meta_1 in ["Tiqit Purchase", "Tiqit Up"]
      )
      |> Repo.aggregate(:count)
    else
      0
    end
  end

  def count_fleeted_tiqits(%Scope{user: user}) do
    me_file = user.me_file
    ledger_header = Repo.get_by(LedgerHeader, me_file_id: me_file.id)

    if ledger_header do
      total_purchases =
        from(e in LedgerEntry,
          where: e.ledger_header_id == ^ledger_header.id,
          where: e.meta_1 in ["Tiqit Purchase", "Tiqit Up"]
        )
        |> Repo.aggregate(:count)

      undone_count =
        from(e in LedgerEntry,
          where: e.ledger_header_id == ^ledger_header.id,
          where: e.meta_1 in ["Tiqit Refund", "Tiqit Undo"]
        )
        |> Repo.aggregate(:count)

      still_linked =
        from(t in Tiqit,
          where: t.me_file_id == ^me_file.id,
          where: is_nil(t.disconnected_at) and is_nil(t.undone_at)
        )
        |> Repo.aggregate(:count)

      max(total_purchases - undone_count - still_linked, 0)
    else
      0
    end
  end

  def count_undone_tiqits(%Scope{user: user}) do
    me_file = user.me_file
    ledger_header = Repo.get_by(LedgerHeader, me_file_id: me_file.id)

    if ledger_header do
      from(e in LedgerEntry,
        where: e.ledger_header_id == ^ledger_header.id,
        where: e.meta_1 in ["Tiqit Refund", "Tiqit Undo"]
      )
      |> Repo.aggregate(:count)
    else
      0
    end
  end

  # --- Discovery queries ---

  def list_discoverable_catalogs do
    catalog_ids_from_catalog_tc =
      from(tc in TiqitClass,
        where: tc.active == true and not is_nil(tc.catalog_id),
        select: tc.catalog_id
      )

    catalog_ids_from_group_tc =
      from(tc in TiqitClass,
        join: cg in ContentGroup,
        on: tc.content_group_id == cg.id,
        where: tc.active == true,
        select: cg.catalog_id
      )

    catalog_ids_from_piece_tc =
      from(tc in TiqitClass,
        join: cp in ContentPiece,
        on: tc.content_piece_id == cp.id,
        join: cg in ContentGroup,
        on: cp.content_group_id == cg.id,
        where: tc.active == true and is_nil(cp.archived_at),
        select: cg.catalog_id
      )

    from(c in Catalog,
      where:
        c.id in subquery(catalog_ids_from_catalog_tc) or
          c.id in subquery(catalog_ids_from_group_tc) or
          c.id in subquery(catalog_ids_from_piece_tc),
      order_by: c.name,
      preload: [
        :creator,
        :tiqit_classes,
        content_groups: [:tiqit_classes, content_pieces: :tiqit_classes]
      ]
    )
    |> Repo.all()
  end

  def list_discoverable_catalogs_by_creator(creator_id) do
    list_discoverable_catalogs()
    |> Enum.filter(&(&1.creator_id == creator_id))
  end

  def list_discoverable_groups(scope \\ nil) do
    {matches, gates} = ContentAudiences.discovery_lookups(scope)

    list_discoverable_catalogs()
    |> Enum.flat_map(&navigable_groups_from_catalog/1)
    |> Enum.filter(&group_visible?(&1, scope, matches, gates))
    |> Enum.sort_by(&group_sort_key(&1, matches, gates))
  end

  @doc """
  Mixed discovery feed: boosted matches first (groups and individual
  pieces), then everything else as "more from creators."
  """
  def list_discovery_feed(scope \\ nil) do
    {matches, gates} = ContentAudiences.discovery_lookups(scope)

    groups =
      list_discoverable_catalogs()
      |> Enum.flat_map(&navigable_groups_from_catalog/1)
      |> Enum.filter(&group_visible?(&1, scope, matches, gates))

    piece_cards =
      groups
      |> Enum.flat_map(&boosted_pieces(&1, scope, matches, gates))

    group_cards =
      Enum.map(groups, fn group ->
        result = ContentAudiences.resolve_group(group, matches, gates)
        %{kind: :group, item: group, resolve: result}
      end)

    {picked, rest} = split_picked(group_cards ++ piece_cards)

    feed = %{
      picked: picked,
      more: Enum.sort_by(rest, &more_title/1)
    }

    ContentEngagement.record_feed_impressions(feed)
    feed
  end

  def filter_visible_pieces(scope, group, pieces) do
    {matches, gates} = ContentAudiences.discovery_lookups(scope)

    Enum.filter(pieces, fn piece ->
      piece = %{piece | content_group: group}
      result = ContentAudiences.resolve_piece(piece, matches, gates)
      result.visible? or entitled_to?(scope, piece)
    end)
  end

  defp navigable_groups_from_catalog(catalog) do
    catalog.content_groups
    |> Enum.filter(&ContentGroup.has_active_content_pieces?(&1.content_pieces))
    |> Enum.map(&%{&1 | catalog: catalog})
  end

  defp group_visible?(group, scope, matches, gates) do
    result = ContentAudiences.resolve_group(group, matches, gates)
    result.visible? or group_entitled?(scope, group)
  end

  defp group_sort_key(group, matches, gates) do
    result = ContentAudiences.resolve_group(group, matches, gates)

    cond do
      result.rank -> {0, result.rank}
      true -> {1, group.title}
    end
  end

  defp boosted_pieces(group, scope, matches, gates) do
    group.content_pieces
    |> Enum.filter(&is_nil(&1.archived_at))
    |> Enum.filter(&Enum.any?(&1.tiqit_classes || []))
    |> Enum.map(&%{&1 | content_group: group})
    |> Enum.flat_map(fn piece ->
      result = ContentAudiences.resolve_piece(piece, matches, gates)

      if result.visible? or entitled_to?(scope, piece) do
        if result.boost_source == :piece do
          [%{kind: :piece, item: piece, resolve: result}]
        else
          []
        end
      else
        []
      end
    end)
  end

  defp split_picked(cards) do
    matched =
      cards
      |> Enum.filter(& &1.resolve.boost_source)
      |> Enum.sort_by(& &1.resolve.rank)

    unmatched = Enum.reject(cards, & &1.resolve.boost_source)

    {picked, overflow} = take_capped(matched, 3)
    {picked, overflow ++ unmatched}
  end

  defp take_capped(cards, per_creator) do
    {picked, overflow, _counts} =
      Enum.reduce(cards, {[], [], %{}}, fn card, {keep, rest, counts} ->
        creator_id = creator_id_of(card)
        n = Map.get(counts, creator_id, 0)

        if n < per_creator do
          {keep ++ [card], rest, Map.put(counts, creator_id, n + 1)}
        else
          {keep, rest ++ [card], counts}
        end
      end)

    {picked, overflow}
  end

  defp creator_id_of(%{kind: :group, item: group}), do: group.catalog.creator_id

  defp creator_id_of(%{kind: :piece, item: piece}),
    do: piece.content_group.catalog.creator_id

  defp more_title(%{kind: :group, item: group}), do: group.title
  defp more_title(%{kind: :piece, item: piece}), do: piece.title

  defp entitled_to?(scope, piece), do: get_valid_tiqit(scope, piece) != nil

  defp group_entitled?(scope, group) do
    Enum.any?(group.content_pieces || [], fn piece ->
      entitled_to?(scope, %{piece | content_group: group})
    end)
  end

  def list_discoverable_groups_by_creator(creator_id, scope \\ nil) do
    list_discoverable_groups(scope)
    |> Enum.filter(fn group -> group.catalog.creator_id == creator_id end)
  end

  def count_group_pieces(group_id) do
    from(cp in ContentPiece,
      where: cp.content_group_id == ^group_id and is_nil(cp.archived_at)
    )
    |> Repo.aggregate(:count)
  end

  def catalog_content_counts(catalog_id) do
    group_count =
      from(cg in ContentGroup, where: cg.catalog_id == ^catalog_id)
      |> Repo.aggregate(:count)

    piece_count =
      from(cp in ContentPiece,
        join: cg in ContentGroup,
        on: cp.content_group_id == cg.id,
        where: cg.catalog_id == ^catalog_id
      )
      |> Repo.aggregate(:count)

    {group_count, piece_count}
  end

  def list_tiqits_by_status(%Scope{user: user}, status) do
    now = DateTime.utc_now()

    base =
      from t in Tiqit,
        join: u in assoc(t, :user),
        where: u.id == ^user.id,
        order_by: [desc: t.purchased_at],
        preload: ^tiqit_content_preload()

    query =
      case status do
        :active ->
          from t in base,
            where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
            where: is_nil(t.expires_at) or t.expires_at > ^now

        :expired ->
          from t in base,
            where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
            where: not is_nil(t.expires_at) and t.expires_at <= ^now,
            where: t.preserved == false

        :preserved ->
          from t in base,
            where: is_nil(t.disconnected_at) and is_nil(t.undone_at),
            where: t.preserved == true

        :fleeted ->
          from t in base,
            where: not is_nil(t.disconnected_at) or not is_nil(t.undone_at)

        _ ->
          base
      end

    Repo.all(query)
  end

  # --- Tiqit actions ---

  def fleet_tiqit!(%Tiqit{} = tiqit) do
    me_file_id = tiqit.me_file_id

    result =
      Repo.transaction(fn ->
        PlaybackPositions.delete_for_tiqit(tiqit.id)
        sanitize_consumer_ledger_entries(tiqit)

        tiqit
        |> Tiqit.changeset(%{disconnected_at: DateTime.utc_now(), me_file_id: nil})
        |> Repo.update!()

        from(e in LedgerEntry, where: e.tiqit_id == ^tiqit.id)
        |> Repo.update_all(set: [tiqit_id: nil])
      end)

    if me_file_id && match?({:ok, _}, result) do
      MeFileStatsBroadcaster.broadcast_ledger_updated(me_file_id)
    end

    result
  end

  def preserve_tiqit(%Tiqit{} = tiqit, preserved) when is_boolean(preserved) do
    tiqit
    |> Tiqit.changeset(%{preserved: preserved})
    |> Repo.update()
  end

  def undo_tiqit!(%Scope{user: user} = _scope, %Tiqit{} = tiqit) do
    tiqit = preload_tiqit_content(tiqit)

    undo_window = System.get_global_variable_int("tiqit_undo_window_hours", 2)
    deadline = DateTime.add(tiqit.purchased_at, undo_window, :hour)
    now = DateTime.utc_now()

    cond do
      tiqit.undone_at != nil ->
        {:error, :already_undone}

      tiqit.disconnected_at != nil ->
        {:error, :already_fleeted}

      is_nil(tiqit.me_file_id) ->
        {:error, :already_fleeted}

      free_tiqit?(tiqit) ->
        {:error, :not_refundable}

      DateTime.compare(now, deadline) != :lt ->
        {:error, :undo_window_expired}

      true ->
        creator = tiqit_entitlement_creator(tiqit)
        catalog = tiqit_entitlement_catalog(tiqit)

        with :ok <- check_undo_limit(user.me_file, creator, catalog) do
          case Repo.transaction(fn ->
                 PlaybackPositions.delete_for_tiqit(tiqit.id)
                 duration_label = format_duration(tiqit.duration_hours)
                 content_title = tiqit_entitlement_title(tiqit)

                 consumer_ledger = Wallets.lock_me_file_header!(user.me_file.id)

                 original_debit =
                   Repo.one(
                     from e in LedgerEntry,
                       where: e.tiqit_id == ^tiqit.id,
                       where: e.ledger_header_id == ^consumer_ledger.id,
                       where: is_nil(e.reversed_ledger_entry_id),
                       order_by: [asc: e.id],
                       limit: 1
                   )

                 if original_debit do
                   Wallets.reverse_ledger_entry!(original_debit, %{
                     description: "*REFUNDED*",
                     meta_1: "Tiqit Refund"
                   })
                 else
                   refund_amount = tiqit.price || (tiqit.tiqit_class && tiqit.tiqit_class.price)

                   Wallets.apply_credit!(consumer_ledger, refund_amount, %{
                     description: "*REFUNDED*",
                     meta_1: "Tiqit Refund"
                   })
                 end

                 reverse_sale_credit(tiqit, catalog, creator, content_title, duration_label)

                 # Sanitize consumer's original purchase entry before unlinking
                 sanitize_consumer_ledger_entries(tiqit, "*REFUNDED*")

                 # Mark tiqit as undone + fleet
                 tiqit
                 |> Tiqit.changeset(%{
                   undone_at: now,
                   disconnected_at: now,
                   me_file_id: nil
                 })
                 |> Repo.update!()

                 # Unlink ledger entries
                 from(e in LedgerEntry, where: e.tiqit_id == ^tiqit.id)
                 |> Repo.update_all(set: [tiqit_id: nil])

                 # Increment undo counter only if creator has finite limit
                 if catalog && catalog.tiqit_undo_limit do
                   increment_undo_count(user.me_file.id, creator.id)
                 end

                 :ok
               end) do
            {:ok, :ok} ->
              MeFileStatsBroadcaster.broadcast_balance_updated(
                user.me_file.id,
                Wallets.available_to_spend(user.me_file)
              )

              MeFileStatsBroadcaster.broadcast_ledger_updated(user.me_file.id)
              {:ok, :ok}

            {:error, reason} ->
              {:error, reason}
          end
        end
    end
  end

  defp sanitize_consumer_ledger_entries(%Tiqit{} = tiqit, description \\ "*FLEETED*") do
    if tiqit.me_file_id do
      consumer_ledger = Repo.get_by(LedgerHeader, me_file_id: tiqit.me_file_id)

      if consumer_ledger do
        from(e in LedgerEntry,
          where: e.tiqit_id == ^tiqit.id,
          where: e.ledger_header_id == ^consumer_ledger.id
        )
        |> Repo.update_all(set: [description: description])
      end
    end
  end

  defp check_undo_limit(me_file, creator, catalog) do
    cond do
      is_nil(catalog) or is_nil(catalog.tiqit_undo_limit) ->
        :ok

      true ->
        count = get_undo_count(me_file.id, creator.id)

        if count < catalog.tiqit_undo_limit do
          :ok
        else
          {:error, :undo_limit_reached}
        end
    end
  end

  defp get_undo_count(me_file_id, creator_id) do
    case Repo.get_by(ConsumerCreatorUndoCount,
           me_file_id: me_file_id,
           creator_id: creator_id
         ) do
      nil -> 0
      record -> record.count
    end
  end

  defp increment_undo_count(me_file_id, creator_id) do
    case Repo.get_by(ConsumerCreatorUndoCount,
           me_file_id: me_file_id,
           creator_id: creator_id
         ) do
      nil ->
        %ConsumerCreatorUndoCount{}
        |> ConsumerCreatorUndoCount.changeset(%{
          me_file_id: me_file_id,
          creator_id: creator_id,
          count: 1
        })
        |> Repo.insert!()

      record ->
        record
        |> ConsumerCreatorUndoCount.changeset(%{count: record.count + 1})
        |> Repo.update!()
    end
  end

  defp sale_ledger(catalog, creator) do
    catalog = catalog && Repo.preload(catalog, [:recipient, creator: :recipient])

    creator =
      case creator do
        %Qlarius.Creators.Creator{} -> Repo.preload(creator, :recipient)
        other -> other
      end

    recipient =
      cond do
        catalog && match?(%Qlarius.Sponster.Recipient{}, catalog.recipient) ->
          catalog.recipient

        catalog && catalog.creator &&
            match?(%Qlarius.Sponster.Recipient{}, catalog.creator.recipient) ->
          catalog.creator.recipient

        match?(%Qlarius.Sponster.Recipient{}, creator && creator.recipient) ->
          creator.recipient

        true ->
          nil
      end

    if recipient do
      Wallets.get_or_create_recipient_ledger_header(recipient)
    else
      Wallets.get_or_create_creator_ledger_header(creator)
    end
  end

  defp reverse_sale_credit(tiqit, catalog, creator, content_title, duration_label) do
    description = "Tiqit undo: #{content_title} (#{duration_label})"

    case sale_credit(tiqit.id) do
      %LedgerEntry{} = credit ->
        Wallets.reverse_ledger_entry!(credit, %{description: description, meta_1: "Tiqit Undo"})

      nil ->
        if creator do
          refund_amount = tiqit.price || (tiqit.tiqit_class && tiqit.tiqit_class.price)

          Wallets.apply_entry!(sale_ledger(catalog, creator), %{
            amt: Decimal.negate(refund_amount),
            payable_delta: Decimal.new("0.00"),
            description: description,
            meta_1: "Tiqit Undo"
          })
        end
    end
  end

  defp sale_credit(tiqit_id) do
    Repo.one(
      from e in LedgerEntry,
        join: h in assoc(e, :ledger_header),
        where: e.tiqit_id == ^tiqit_id,
        where: is_nil(e.reversed_ledger_entry_id),
        where: not is_nil(h.recipient_id) or not is_nil(h.creator_id),
        where: e.amt > 0,
        order_by: [asc: e.id],
        limit: 1
    )
  end

  defp tiqit_class_catalog(%TiqitClass{} = tc) do
    cond do
      tc.content_piece && tc.content_piece.content_group ->
        tc.content_piece.content_group.catalog

      tc.content_group && tc.content_group.catalog ->
        tc.content_group.catalog

      tc.catalog ->
        tc.catalog

      true ->
        nil
    end
  end

  defp tiqit_content_preload do
    [
      content_piece: [content_group: [catalog: [:creator, :recipient]]],
      content_group: [catalog: [:creator, :recipient]],
      catalog: [:creator, :recipient],
      tiqit_class: [
        content_piece: [content_group: [catalog: [:creator, :recipient]]],
        content_group: [catalog: [:creator, :recipient]],
        catalog: [:creator, :recipient]
      ]
    ]
  end

  defp preload_tiqit_content(tiqit), do: Repo.preload(tiqit, tiqit_content_preload())

  defp tiqit_entitlement_creator(%Tiqit{} = tiqit) do
    cond do
      match?(%ContentPiece{}, tiqit.content_piece) and tiqit.content_piece.content_group ->
        tiqit.content_piece.content_group.catalog.creator

      match?(%ContentGroup{}, tiqit.content_group) and tiqit.content_group.catalog ->
        tiqit.content_group.catalog.creator

      match?(%Catalog{}, tiqit.catalog) ->
        tiqit.catalog.creator

      match?(%TiqitClass{}, tiqit.tiqit_class) ->
        tiqit_class_creator(tiqit.tiqit_class)

      true ->
        nil
    end
  end

  defp tiqit_entitlement_catalog(%Tiqit{} = tiqit) do
    cond do
      match?(%ContentPiece{}, tiqit.content_piece) and tiqit.content_piece.content_group ->
        tiqit.content_piece.content_group.catalog

      match?(%ContentGroup{}, tiqit.content_group) and tiqit.content_group.catalog ->
        tiqit.content_group.catalog

      match?(%Catalog{}, tiqit.catalog) ->
        tiqit.catalog

      match?(%TiqitClass{}, tiqit.tiqit_class) ->
        tiqit_class_catalog(tiqit.tiqit_class)

      true ->
        nil
    end
  end

  defp tiqit_entitlement_title(%Tiqit{content_piece: %ContentPiece{title: title}}), do: title
  defp tiqit_entitlement_title(%Tiqit{content_group: %ContentGroup{title: title}}), do: title
  defp tiqit_entitlement_title(%Tiqit{catalog: %Catalog{name: name}}), do: name

  defp tiqit_entitlement_title(%Tiqit{tiqit_class: %TiqitClass{} = class}),
    do: tiqit_content_title(class)

  defp tiqit_entitlement_title(_), do: "Unknown"

  defp default_tiqit_class_grid() do
    [
      %{3 => %{catalog: 0.50, group: 0.25, piece: 0.10}},
      %{24 => %{catalog: 0.75, group: 0.50, piece: 0.25}},
      %{168 => %{catalog: 1.50, group: 0.75, piece: 0.50}},
      %{720 => %{catalog: 3.00, group: 1.00, piece: 0.75}}
    ]
  end
end
