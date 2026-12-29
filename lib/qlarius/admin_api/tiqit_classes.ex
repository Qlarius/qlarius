defmodule Qlarius.AdminApi.TiqitClasses do
  @moduledoc """
  Tiqit class reads and admin price writes.

  A class is the price template for new purchases. Purchases keep their own
  price, duration, and scope, so changing or deleting a class does not change
  a completed purchase. An unclaimed gift still reloads its class when it is
  claimed, so a delete that a gift row still references is skipped.
  """

  import Ecto.Query

  require Logger

  alias Qlarius.AdminApi.Params
  alias Qlarius.ContentSharing.WillCallTiqit
  alias Qlarius.Repo
  alias Qlarius.Tiqit.Arcade.Catalog
  alias Qlarius.Tiqit.Arcade.ContentGroup
  alias Qlarius.Tiqit.Arcade.ContentPiece
  alias Qlarius.Tiqit.Arcade.TiqitClass

  @max_records 5000
  @max_price Decimal.new("99999999.99")
  @claimable_gift_statuses ["at_will_call", "claim_check_required"]
  @scopes ~w(catalog content_group content_piece content_group_pieces)

  def list(params) do
    filters =
      [
        catalog_id: Params.integer(params["catalog_id"]),
        content_group_id: Params.integer(params["content_group_id"]),
        content_piece_id: Params.integer(params["content_piece_id"])
      ]
      |> Enum.reject(fn {_key, id} -> is_nil(id) end)

    if filters == [] do
      {:error, :tiqit_class_scope_required}
    else
      classes =
        Enum.reduce(filters, TiqitClass, fn {field, id}, query ->
          where(query, [t], field(t, ^field) == ^id)
        end)
        |> order_by([t], asc: t.duration_hours, asc: t.id)
        |> Repo.all()

      {:ok, classes}
    end
  end

  def create(params, opts) do
    with {:ok, target} <- fetch_target(params),
         {:ok, duration} <- parse_duration(params, required: true),
         {:ok, price} <- parse_price(params["price"]) do
      run([{:create, target, duration, price}], opts)
    end
  end

  def update(id, params, opts) do
    with {:ok, class} <- fetch_class(id),
         {:ok, price} <- parse_price(params["price"]),
         :ok <- reject_scope_change(params) do
      run([{:update, class, price}], opts)
    end
  end

  def delete(id, opts) do
    with {:ok, class} <- fetch_class(id) do
      run([{:delete, class}], opts)
    end
  end

  def bulk(params, opts) do
    with {:ok, steps} <- bulk_steps(params) do
      run(steps, opts)
    end
  end

  defp bulk_steps(%{"ops" => ops} = params) when is_list(ops) do
    if grid_request?(params) do
      {:error, :invalid_bulk}
    else
      with :ok <- check_limit(length(ops)),
           {:ok, steps} <- parse_ops(ops) do
        {:ok, steps}
      end
    end
  end

  defp bulk_steps(%{"ops" => _}), do: {:error, :invalid_bulk}

  defp bulk_steps(params) do
    if grid_request?(params), do: grid_steps(params), else: {:error, :invalid_bulk}
  end

  defp grid_request?(params) do
    Map.has_key?(params, "scope") or Map.has_key?(params, "grid") or Map.has_key?(params, "mode")
  end

  defp grid_steps(params) do
    with {:ok, scope} <- parse_grid_scope(params["scope"]),
         {:ok, object_id} <- parse_object_id(params["object_id"]),
         {:ok, mode} <- parse_mode(params["mode"]),
         {:ok, remove_missing?} <- parse_remove_missing(params, mode),
         {:ok, grid} <- parse_grid(params["grid"]),
         {:ok, targets} <- grid_targets(scope, object_id) do
      steps =
        Enum.flat_map(targets, fn target ->
          grid_target_steps(target, grid, mode, remove_missing?)
        end)

      with :ok <- check_limit(length(steps)), do: {:ok, steps}
    end
  end

  defp grid_target_steps(target, grid, "fill_missing", _remove_missing?) do
    Enum.map(grid, fn {duration, price} -> {:fill, target, duration, price} end)
  end

  defp grid_target_steps(target, grid, "overwrite", remove_missing?) do
    upserts = Enum.map(grid, fn {duration, price} -> {:upsert, target, duration, price} end)

    removals =
      if remove_missing? do
        keep = MapSet.new(grid, fn {duration, _price} -> duration end)

        target
        |> classes_for()
        |> Enum.reject(&MapSet.member?(keep, &1.duration_hours))
        |> Enum.map(&{:delete, &1})
      else
        []
      end

    upserts ++ removals
  end

  defp parse_ops(ops) do
    ops
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {op, index}, {:ok, steps, seen} ->
      case parse_op(op) do
        {:ok, step} ->
          key = step_key(step)

          if MapSet.member?(seen, key) do
            {:halt, {:error, {:duplicate_operation, index}}}
          else
            {:cont, {:ok, [step | steps], MapSet.put(seen, key)}}
          end

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, steps, _seen} -> {:ok, Enum.reverse(steps)}
      error -> error
    end
  end

  defp parse_op(%{"op" => "upsert"} = op) do
    with {:ok, target} <- fetch_target(op),
         {:ok, duration} <- parse_duration(op, required: true),
         {:ok, price} <- parse_price(op["price"]) do
      {:ok, {:upsert, target, duration, price}}
    end
  end

  defp parse_op(%{"op" => "delete", "id" => id}) do
    with {:ok, class} <- fetch_class(id), do: {:ok, {:delete, class}}
  end

  defp parse_op(%{"op" => "delete"} = op) do
    with {:ok, target} <- fetch_target(op),
         {:ok, duration} <- parse_duration(op, required: true) do
      {:ok, {:delete_duration, target, duration}}
    end
  end

  defp parse_op(_), do: {:error, :invalid_operation}

  defp step_key({:upsert, target, duration, _price}), do: {:duration, target.key, duration}
  defp step_key({:delete_duration, target, duration}), do: {:duration, target.key, duration}
  defp step_key({:delete, class}), do: {:class, class.id}

  defp run(steps, opts) do
    dry_run? = opts[:dry_run] == true

    Repo.transaction(fn ->
      planned = Enum.map(steps, &plan/1)

      records =
        if dry_run? do
          planned
        else
          Enum.map(planned, &apply_record(&1, opts[:actor]))
        end

      %{
        dry_run: dry_run?,
        result: if(dry_run?, do: "would_apply", else: "applied"),
        records: Enum.map(records, &public_record/1),
        totals: totals(records)
      }
    end)
  end

  defp plan({:create, target, duration, price}) do
    case find_class(target, duration) do
      nil ->
        base_record("create", target, duration, nil, price, nil)

      _existing ->
        Repo.rollback(:duplicate_duration)
    end
  end

  defp plan({:upsert, target, duration, price}) do
    case find_class(target, duration) do
      nil -> base_record("create", target, duration, nil, price, nil)
      class -> plan_price(class, target, price)
    end
  end

  defp plan({:fill, target, duration, price}) do
    case find_class(target, duration) do
      nil ->
        base_record("create", target, duration, nil, price, nil)

      class ->
        base_record("skip", target, duration, class.price, class.price, "already_present", class)
    end
  end

  defp plan({:update, class, price}) do
    plan_price(class, target_for_class(class), price)
  end

  defp plan({:delete, class}) do
    plan_delete(class, target_for_class(class))
  end

  defp plan({:delete_duration, target, duration}) do
    case find_class(target, duration) do
      nil ->
        base_record("skip", target, duration, nil, nil, "already_absent")

      class ->
        plan_delete(class, target)
    end
  end

  defp plan_price(class, target, price) do
    if Decimal.equal?(class.price, price) do
      base_record(
        "skip",
        target,
        class.duration_hours,
        class.price,
        class.price,
        "unchanged",
        class
      )
    else
      base_record("update", target, class.duration_hours, class.price, price, nil, class)
    end
  end

  defp plan_delete(class, target) do
    case gift_block(class.id) do
      nil ->
        base_record("delete", target, class.duration_hours, class.price, nil, nil, class)

      reason ->
        base_record("skip", target, class.duration_hours, class.price, class.price, reason, class)
    end
  end

  defp apply_record(%{action: "skip"} = record, _actor), do: record

  defp apply_record(%{action: "create"} = record, actor) do
    class =
      record.target
      |> new_class(record.duration_hours, record.after_price)
      |> Repo.insert!()

    log_write(actor, "create", class, nil, class.price)
    %{record | tiqit_class_id: class.id}
  end

  defp apply_record(%{action: "update"} = record, actor) do
    class = Repo.get!(TiqitClass, record.tiqit_class_id)

    updated =
      class
      |> TiqitClass.changeset(%{price: record.after_price})
      |> Repo.update!()

    log_write(actor, "update", updated, class.price, updated.price)
    record
  end

  defp apply_record(%{action: "delete"} = record, actor) do
    class =
      Repo.one!(from t in TiqitClass, where: t.id == ^record.tiqit_class_id, lock: "FOR UPDATE")

    case gift_block(class.id) do
      nil ->
        Repo.delete!(class)
        log_write(actor, "delete", class, class.price, nil)
        record

      reason ->
        %{record | action: "skip", reason: reason, after_price: class.price}
    end
  end

  defp new_class(target, duration, price) do
    attrs = %{duration_hours: duration, price: price}

    struct(TiqitClass, Map.put(target.fk, :active, target.active))
    |> TiqitClass.changeset(attrs)
  end

  defp gift_block(class_id) do
    statuses =
      Repo.all(
        from w in WillCallTiqit,
          where: w.tiqit_class_id == ^class_id,
          select: w.will_call_status
      )

    cond do
      statuses == [] -> nil
      Enum.any?(statuses, &(&1 in @claimable_gift_statuses)) -> "unclaimed_gift"
      true -> "gift_reference"
    end
  end

  defp find_class(target, duration) do
    query =
      from t in TiqitClass,
        where: field(t, ^target.field) == ^target.id

    query =
      if is_nil(duration) do
        where(query, [t], is_nil(t.duration_hours))
      else
        where(query, [t], t.duration_hours == ^duration)
      end

    query
    |> order_by([t], asc: t.id)
    |> limit(1)
    |> Repo.one()
  end

  defp classes_for(target) do
    Repo.all(from t in TiqitClass, where: field(t, ^target.field) == ^target.id)
  end

  defp fetch_class(id) do
    case Params.integer(id) do
      nil ->
        {:error, :not_found}

      id ->
        case Repo.get(TiqitClass, id) do
          nil -> {:error, :not_found}
          class -> {:ok, class}
        end
    end
  end

  defp fetch_target(params) do
    ids =
      [
        catalog: Params.integer(params["catalog_id"]),
        content_group: Params.integer(params["content_group_id"]),
        content_piece: Params.integer(params["content_piece_id"])
      ]
      |> Enum.reject(fn {_scope, id} -> is_nil(id) end)

    case ids do
      [{scope, id}] -> load_target(scope, id)
      _ -> {:error, :invalid_tiqit_scope}
    end
  end

  defp load_target(:catalog, id) do
    case Repo.get(Catalog, id) do
      nil -> {:error, :catalog_not_found}
      catalog -> {:ok, catalog_target(catalog)}
    end
  end

  defp load_target(:content_group, id) do
    case Repo.get(ContentGroup, id) do
      nil -> {:error, :content_group_not_found}
      group -> {:ok, group_target(group)}
    end
  end

  defp load_target(:content_piece, id) do
    case Repo.get(ContentPiece, id) do
      nil -> {:error, :content_piece_not_found}
      %{archived_at: archived_at} when not is_nil(archived_at) -> {:error, :piece_archived}
      piece -> {:ok, piece_target(piece)}
    end
  end

  defp grid_targets("catalog", id), do: load_targets(:catalog, id)
  defp grid_targets("content_group", id), do: load_targets(:content_group, id)
  defp grid_targets("content_piece", id), do: load_targets(:content_piece, id)

  defp grid_targets("content_group_pieces", id) do
    case Repo.get(ContentGroup, id) do
      nil ->
        {:error, :content_group_not_found}

      group ->
        pieces =
          Repo.all(
            from p in ContentPiece,
              where: p.content_group_id == ^group.id and is_nil(p.archived_at),
              order_by: [asc: p.display_order, asc: p.id]
          )

        {:ok, Enum.map(pieces, &piece_target/1)}
    end
  end

  defp load_targets(scope, id) do
    case load_target(scope, id) do
      {:ok, target} -> {:ok, [target]}
      error -> error
    end
  end

  defp catalog_target(catalog) do
    %{
      key: {:catalog, catalog.id},
      scope: "catalog",
      field: :catalog_id,
      id: catalog.id,
      name: catalog.name,
      active: true,
      fk: %{catalog_id: catalog.id}
    }
  end

  defp group_target(group) do
    %{
      key: {:content_group, group.id},
      scope: "content_group",
      field: :content_group_id,
      id: group.id,
      name: group.title,
      active: true,
      fk: %{content_group_id: group.id}
    }
  end

  defp piece_target(piece) do
    %{
      key: {:content_piece, piece.id},
      scope: "content_piece",
      field: :content_piece_id,
      id: piece.id,
      name: piece.title,
      active: true,
      fk: %{content_piece_id: piece.id}
    }
  end

  defp target_for_class(%TiqitClass{catalog_id: id} = class) when not is_nil(id) do
    catalog_target(Repo.get!(Catalog, class.catalog_id))
  end

  defp target_for_class(%TiqitClass{content_group_id: id} = class) when not is_nil(id) do
    group_target(Repo.get!(ContentGroup, class.content_group_id))
  end

  defp target_for_class(%TiqitClass{content_piece_id: id} = class) when not is_nil(id) do
    piece_target(Repo.get!(ContentPiece, class.content_piece_id))
  end

  defp parse_duration(params, required: true) do
    if Map.has_key?(params, "duration_hours") do
      parse_duration_value(params["duration_hours"])
    else
      {:error, :invalid_duration}
    end
  end

  defp parse_duration_value(nil), do: {:ok, nil}

  defp parse_duration_value(value) do
    case Params.integer(value) do
      hours when is_integer(hours) and hours > 0 -> {:ok, hours}
      _ -> {:error, :invalid_duration}
    end
  end

  defp parse_price(nil), do: {:error, :invalid_price}

  defp parse_price(value) when is_integer(value), do: validate_price(Decimal.new(value))

  defp parse_price(value) when is_float(value) do
    value
    |> Decimal.from_float()
    |> Decimal.round(2)
    |> validate_price()
  end

  defp parse_price(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {decimal, ""} -> validate_price(decimal)
      _ -> {:error, :invalid_price}
    end
  end

  defp parse_price(_), do: {:error, :invalid_price}

  defp validate_price(price) do
    rounded = Decimal.round(price, 2)

    cond do
      Decimal.compare(price, Decimal.new(0)) == :lt -> {:error, :invalid_price}
      Decimal.compare(price, @max_price) == :gt -> {:error, :invalid_price}
      not Decimal.equal?(price, rounded) -> {:error, :invalid_price}
      true -> {:ok, rounded}
    end
  end

  defp parse_grid_scope(scope) when scope in @scopes, do: {:ok, scope}
  defp parse_grid_scope(_), do: {:error, :invalid_tiqit_scope}

  defp parse_object_id(value) do
    case Params.integer(value) do
      nil -> {:error, :invalid_tiqit_scope}
      id -> {:ok, id}
    end
  end

  defp parse_mode(mode) when mode in ["overwrite", "fill_missing"], do: {:ok, mode}
  defp parse_mode(_), do: {:error, :invalid_price_mode}

  defp parse_remove_missing(params, "overwrite") do
    case Map.get(params, "remove_missing", false) do
      value when value in [true, "true", "1"] -> {:ok, true}
      value when value in [false, "false", "0", nil] -> {:ok, false}
      _ -> {:error, :invalid_bulk}
    end
  end

  defp parse_remove_missing(_params, "fill_missing"), do: {:ok, false}

  defp parse_grid(grid) when is_list(grid) and grid != [] do
    grid
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn row, {:ok, rows, seen} ->
      with true <- is_map(row),
           {:ok, duration} <- parse_duration(row, required: true),
           {:ok, price} <- parse_price(row["price"]) do
        if MapSet.member?(seen, duration) do
          {:halt, {:error, :duplicate_duration}}
        else
          {:cont, {:ok, [{duration, price} | rows], MapSet.put(seen, duration)}}
        end
      else
        false -> {:halt, {:error, :invalid_bulk}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, rows, _seen} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp parse_grid(_), do: {:error, :invalid_bulk}

  defp reject_scope_change(params) do
    if Enum.any?(
         ~w(catalog_id content_group_id content_piece_id duration_hours),
         &Map.has_key?(params, &1)
       ) do
      {:error, :tiqit_class_immutable}
    else
      :ok
    end
  end

  defp check_limit(count) when count > @max_records, do: {:error, :too_many_tiqit_writes}
  defp check_limit(_count), do: :ok

  defp base_record(action, target, duration, before_price, after_price, reason, class \\ nil) do
    %{
      action: action,
      reason: reason,
      scope: target.scope,
      object_id: target.id,
      object_name: target.name,
      tiqit_class_id: class && class.id,
      duration_hours: duration,
      before_price: before_price,
      after_price: after_price,
      target: target
    }
  end

  defp public_record(record) do
    %{
      action: record.action,
      reason: record.reason,
      scope: record.scope,
      object_id: record.object_id,
      object_name: record.object_name,
      tiqit_class_id: record.tiqit_class_id,
      duration_hours: record.duration_hours,
      before_price: price_json(record.before_price),
      after_price: price_json(record.after_price)
    }
  end

  defp price_json(nil), do: nil
  defp price_json(price), do: price |> Decimal.round(2) |> Decimal.to_string(:normal)

  defp totals(records) do
    %{
      by_action: count_by(records, & &1.action, ~w(create update delete skip)),
      by_scope: count_by(records, & &1.scope, ~w(catalog content_group content_piece))
    }
  end

  defp count_by(records, fun, keys) do
    counts = Enum.frequencies_by(records, fun)
    Map.new(keys, fn key -> {key, Map.get(counts, key, 0)} end)
  end

  defp log_write(actor, action, class, before_price, after_price) do
    actor = actor || %{}

    Logger.info("admin tiqit price #{action}",
      admin_user_id: actor[:user_id],
      admin_token: actor[:token],
      tiqit_class_id: class.id,
      catalog_id: class.catalog_id,
      content_group_id: class.content_group_id,
      content_piece_id: class.content_piece_id,
      duration_hours: class.duration_hours,
      before_price: price_json(before_price),
      after_price: price_json(after_price)
    )
  end
end
