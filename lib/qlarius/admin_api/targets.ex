defmodule Qlarius.AdminApi.Targets do
  @moduledoc """
  Assembles marketer or creator targets from trait groups that already exist.

  Bands are built bullseye outward. Each id in `drop_order` adds the next band
  without that group, which is the shape bids and population both expect.
  """

  import Ecto.Query

  alias Qlarius.AdminApi.Cosmetic
  alias Qlarius.ApiRef
  alias Qlarius.Repo

  alias Qlarius.Sponster.Campaigns.{
    AgeGate,
    AntiGroupSuggestions,
    Campaign,
    Target,
    TargetBand,
    TargetBandTraitGroup,
    TargetPrerequisites,
    Targets,
    TraitGroup
  }

  def list(params) do
    from(t in Target, order_by: [desc: t.id])
    |> filter_owner(params)
    |> filter_archived(params["archived"])
    |> filter_prefix(params["api_ref_prefix"])
    |> limit(100)
    |> Repo.all()
  end

  def fetch(id) do
    case Repo.get(Target, id) do
      nil -> {:error, :not_found}
      target -> {:ok, present(target)}
    end
  end

  def build(scope, params, opts) do
    TargetPrerequisites.transaction(fn -> build_locked(scope, params, opts) end)
  end

  defp build_locked(scope, params, opts) do
    with :ok <- require_ref(params["api_ref"]),
         {:ok, owner} <- owner(params),
         {:ok, groups} <- load_groups(params["bullseye"], owner),
         {:ok, planned} <- plan(groups, params["drop_order"] || []) do
      existing = Repo.get_by(Target, api_ref: params["api_ref"])

      cond do
        opts[:dry_run] && is_nil(existing) ->
          with :ok <- check_planned_bands(nil, planned) do
            {:ok, %{result: "would_create", bands: Enum.map(planned, &band_plan/1), target: nil}}
          end

        opts[:dry_run] && same_owner?(existing, owner) ->
          with :ok <- check_planned_bands(existing, planned) do
            {:ok,
             %{
               result: "would_update",
               bands: Enum.map(planned, &band_plan/1),
               target: present(existing)
             }}
          end

        existing && !same_owner?(existing, owner) ->
          {:error, {:api_ref_conflict, params["api_ref"]}}

        existing && params["on_existing"] != "update" ->
          {:ok,
           %{
             result: "matched",
             matched: true,
             bands: current_bands(existing),
             target: present(existing)
           }}

        existing ->
          rebuild(existing, planned, params)

        true ->
          create(scope, owner, planned, params)
      end
    end
  end

  @doc """
  Change title and description only. A frozen or launched target can still be
  renamed; bands, groups, bids, and frozen state are left as they are.
  """
  def rename(target, params, opts) do
    case Cosmetic.change(target, params, opts) do
      {:ok, %{attrs: attrs, differences: differences, result: result}} when attrs != %{} ->
        case Targets.update_target(target, attrs) do
          {:ok, target} ->
            Cosmetic.audit("target_renamed", target.id, differences)
            {:ok, %{result: result, record: present(target), differences: differences}}

          {:error, reason} ->
            {:error, reason}
        end

      {:ok, %{differences: differences, result: result}} ->
        {:ok, %{result: result, record: present(target), differences: differences}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def add_band(target, trait_group_ids) do
    with :ok <- editable(target) do
      Targets.create_outer_band(target.id, List.wrap(trait_group_ids) |> Enum.map(&int/1))
    end
  end

  def delete_outermost(target) do
    with :ok <- editable(target) do
      Targets.delete_outermost_band(target.id)
    end
  end

  def clone(scope, target, params) do
    with :ok <- require_ref(params["api_ref"]) do
      dest = dest_owner(params, target)

      if dest == owner_of(target) do
        copy_structure(target, dest, params)
      else
        case Targets.clone_across_orgs(scope, target, dest,
               title: params["title"] || target.title,
               api_ref: params["api_ref"]
             ) do
          {:ok, clone} ->
            {:ok, present(clone)}

          {:error, reason} ->
            {:error, reason}
        end
      end
    end
  end

  def populate(target), do: Targets.trigger_population(target)

  def population(target) do
    counts = Targets.get_band_population_counts(target.id)
    bands = Targets.get_bands_for_target(target.id)

    %{
      population_status: target.population_status,
      last_populated_at: target.last_populated_at,
      bands:
        Enum.map(bands, fn band ->
          %{
            id: band.id,
            label: Targets.band_label(band, bands),
            count: Map.get(counts, band.id, 0)
          }
        end)
    }
  end

  def delete(target, opts) do
    cond do
      Targets.used_in_campaign?(target.id) ->
        {:error, {:has_dependents, %{campaigns: 1}}}

      opts[:dry_run] ->
        {:ok, %{result: "would_delete", removes: %{target: target.id}}}

      true ->
        with {:ok, _} <- Targets.delete_target(target) do
          {:ok, %{result: "deleted", removes: %{target: target.id}}}
        end
    end
  end

  defp create(_scope, owner, planned, params) do
    attrs =
      %{
        "title" => params["title"],
        "description" => params["description"],
        "api_ref" => params["api_ref"]
      }
      |> Map.merge(owner_attrs(owner))

    with :ok <- check_planned_bands(nil, planned),
         {:ok, target} <- Targets.create_target(attrs),
         :ok <- write_bands(target, planned) do
      {:ok, %{result: "created", target: present(target), bands: Enum.map(planned, &band_plan/1)}}
    end
  end

  defp rebuild(target, planned, params) do
    with :ok <- editable(target),
         :ok <- check_planned_bands(target, planned),
         {:ok, target} <-
           Targets.update_target(target, Map.take(params, ["title", "description"])),
         :ok <- clear_bands(target),
         :ok <- write_bands(target, planned) do
      {:ok, %{result: "updated", target: present(target), bands: Enum.map(planned, &band_plan/1)}}
    end
  end

  defp check_planned_bands(target, planned) do
    target_id = target && target.id

    planned_bands =
      planned
      |> Enum.with_index()
      |> Enum.map(fn {groups, idx} ->
        %{
          id: nil,
          target_id: target_id,
          is_bullseye: if(idx == 0, do: "1", else: "0"),
          trait_groups: groups
        }
      end)

    with :ok <- TargetPrerequisites.validate_bands(planned_bands) do
      if target_id, do: AgeGate.check_campaigns_using_target(target_id, planned_bands), else: :ok
    end
  end

  defp write_bands(target, planned) do
    Enum.each(Enum.with_index(planned), fn {groups, index} ->
      band =
        %TargetBand{}
        |> TargetBand.changeset(%{
          target_id: target.id,
          is_bullseye: if(index == 0, do: "1", else: "0")
        })
        |> Repo.insert!()

      write_band_links(band.id, groups)
    end)

    :ok
  end

  defp write_band_links(band_id, groups) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    rows =
      Enum.map(groups, fn group ->
        %{target_band_id: band_id, trait_group_id: group.id, created_at: now, updated_at: now}
      end)

    if rows != [], do: Repo.insert_all(TargetBandTraitGroup, rows)
  end

  defp clear_bands(target) do
    Targets.depopulate_target(target.id)
    band_ids = from(tb in TargetBand, where: tb.target_id == ^target.id, select: tb.id)

    Repo.delete_all(
      from(tbtg in TargetBandTraitGroup, where: tbtg.target_band_id in subquery(band_ids))
    )

    Repo.delete_all(from(tb in TargetBand, where: tb.target_id == ^target.id))
    :ok
  end

  defp copy_structure(target, dest, params) do
    TargetPrerequisites.transaction(fn -> copy_structure_locked(target, dest, params) end)
  end

  defp copy_structure_locked(target, dest, params) do
    attrs =
      %{
        "title" => params["title"] || "#{target.title} copy",
        "description" => target.description,
        "api_ref" => params["api_ref"]
      }
      |> Map.merge(owner_attrs(dest))

    bands = Targets.get_bands_for_target(target.id)

    with :ok <- TargetPrerequisites.validate_bands(bands),
         {:ok, clone} <- Targets.create_target(attrs) do
      Enum.each(bands, fn band ->
        {:ok, copied} =
          %TargetBand{}
          |> TargetBand.changeset(%{
            target_id: clone.id,
            is_bullseye: band.is_bullseye || "0",
            user_created_by: band.user_created_by
          })
          |> Repo.insert()

        write_band_links(copied.id, band.trait_groups)
      end)

      {:ok, present(clone)}
    end
  end

  defp plan(groups, drop_order) when is_list(drop_order) do
    by_id = Map.new(groups, &{&1.id, &1})
    drops = Enum.map(drop_order, fn step -> Enum.map(List.wrap(step), &int/1) end)
    drop_ids = List.flatten(drops)

    cond do
      Enum.any?(drop_ids, &(not Map.has_key?(by_id, &1))) ->
        {:error, :drop_not_in_bullseye}

      length(Enum.uniq(drop_ids)) != length(drop_ids) or [] in drops ->
        {:error, :band_drop_mismatch}

      true ->
        {planned, _} =
          Enum.reduce(drops, {[groups], groups}, fn step, {acc, current} ->
            next = Enum.reject(current, &(&1.id in step))
            {acc ++ [next], next}
          end)

        cond do
          Enum.any?(planned, &(&1 == [])) ->
            {:error, :empty_band}

          Enum.any?(planned, &(Targets.include_groups(&1) == [])) ->
            {:error, :include_group_required}

          (overlap = both_roles_overlap(groups)) != [] ->
            {:error, {:trait_in_both_roles, overlap}}

          true ->
            {:ok, Enum.map(planned, &include_first/1)}
        end
    end
  end

  defp plan(_groups, _drop_order), do: {:error, :band_drop_mismatch}

  # Include groups attach before Anti-Trait Groups so a band is never anti-only
  # mid-build.
  defp include_first(groups), do: Targets.include_groups(groups) ++ Targets.anti_groups(groups)

  defp both_roles_overlap(groups) do
    groups
    |> Targets.anti_groups()
    |> Enum.flat_map(&Targets.opposite_role_overlap(groups, &1))
    |> Enum.uniq()
  end

  defp load_groups(ids, owner) when is_list(ids) do
    ids = Enum.map(ids, &int/1)
    groups = from(tg in TraitGroup, where: tg.id in ^ids) |> Repo.all()
    found = Map.new(groups, &{&1.id, &1})

    cond do
      Enum.any?(ids, &is_nil/1) or Enum.any?(ids, &(not Map.has_key?(found, &1))) ->
        {:error, :trait_group_not_found}

      Enum.any?(groups, &(not same_owner?(&1, owner) or not is_nil(&1.deactivated_at))) ->
        {:error, :trait_group_not_available}

      true ->
        groups = groups |> Repo.preload(:traits) |> Map.new(&{&1.id, &1})
        {:ok, Enum.map(Enum.uniq(ids), &Map.fetch!(groups, &1))}
    end
  end

  defp load_groups(_, _), do: {:error, :trait_group_not_found}

  defp band_plan(groups) do
    ids = Enum.map(groups, & &1.id)
    reach = Targets.reach_for_groups(ids)

    %{
      trait_group_ids: ids,
      include_group_ids: groups |> Targets.include_groups() |> Enum.map(& &1.id),
      anti_group_ids: groups |> Targets.anti_groups() |> Enum.map(& &1.id),
      estimated_reach: reach.reach,
      included: reach.included,
      removed: reach.removed,
      reach_note: "Near-zero reach on a local database is expected."
    }
  end

  @doc """
  Anti-Trait Group suggestions for a target, shaped for JSON.
  """
  def suggestions(target) do
    data = AntiGroupSuggestions.for_target(target.id)

    %{
      target_id: target.id,
      frozen: data.frozen?,
      count: AntiGroupSuggestions.count(data),
      topics: Enum.map(data.topics, &suggestion_topic/1),
      dismissed: Enum.map(data.dismissed, &suggestion_topic/1)
    }
  end

  defp suggestion_topic(%{parent: parent, traits: traits}) do
    %{
      parent_trait_id: parent && parent.id,
      parent_trait_name: parent && parent.trait_name,
      traits:
        Enum.map(traits, fn row ->
          %{
            trait_id: row.trait.id,
            trait_name: row.trait.trait_name,
            severity: row.severity,
            because: row.because,
            note: row.note
          }
        end)
    }
  end

  def dismiss_suggestion(target, parent_trait_id) do
    case int(parent_trait_id) do
      nil ->
        {:error, :parent_trait_id_required}

      id ->
        with {:ok, _} <- AntiGroupSuggestions.dismiss(target.id, id) do
          {:ok, suggestions(target)}
        end
    end
  end

  def reopen_suggestion(target, parent_trait_id) do
    case int(parent_trait_id) do
      nil ->
        {:error, :parent_trait_id_required}

      id ->
        :ok = AntiGroupSuggestions.reopen(target.id, id)
        {:ok, suggestions(target)}
    end
  end

  @doc """
  Attaches an existing Anti-Trait Group to a target's bands. `band_ids` chooses
  bands; default is every band. A dry run runs the same checks and saves nothing.
  """
  def attach_anti_group(target, params, opts \\ []) do
    band_ids = params["band_ids"] && params["band_ids"] |> List.wrap() |> Enum.map(&int/1)

    with {:ok, group} <- load_anti_group(params["trait_group_id"], owner_of(target)) do
      if opts[:dry_run] do
        preview_attach(target, group, band_ids)
      else
        write_attach(target, group, band_ids)
      end
    end
  end

  defp write_attach(target, group, band_ids) do
    case Targets.attach_anti_group(target.id, group.id, band_ids: band_ids) do
      {:ok, attached} -> {:ok, attach_body("attached", group.id, attached)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp preview_attach(target, group, band_ids) do
    Repo.transaction(fn ->
      case Targets.attach_anti_group(target.id, group.id, band_ids: band_ids) do
        {:ok, attached} ->
          Repo.rollback({:dry_run, attach_body("would_attach", group.id, attached)})

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
    |> case do
      {:error, {:dry_run, body}} -> {:ok, body}
      {:error, reason} -> {:error, reason}
    end
  end

  defp attach_body(result, group_id, band_ids) do
    %{result: result, trait_group_id: group_id, band_ids: band_ids}
  end

  defp load_anti_group(id, owner) do
    with {:ok, [group]} <- load_groups([id], owner) do
      if TraitGroup.anti?(group), do: {:ok, group}, else: {:error, :anti_group_required}
    end
  end

  defp current_bands(target) do
    target.id
    |> Targets.get_bands_for_target()
    |> Enum.map(fn band -> %{trait_group_ids: Enum.map(band.trait_groups, & &1.id)} end)
  end

  defp present(target) do
    bands = Targets.get_bands_for_target(target.id, groups_only: true)

    %{
      id: target.id,
      api_ref: target.api_ref,
      title: target.title,
      description: target.description,
      marketer_id: target.marketer_id,
      creator_id: target.creator_id,
      population_status: target.population_status,
      archived_at: target.archived_at,
      frozen: Targets.is_frozen?(target.id),
      campaigns: Repo.all(from(c in Campaign, where: c.target_id == ^target.id, select: c.id)),
      bands:
        Enum.map(bands, fn band ->
          %{
            id: band.id,
            label: Targets.band_label(band, bands),
            trait_groups: Enum.map(band.trait_groups, & &1.id),
            include_groups: band.trait_groups |> Targets.include_groups() |> Enum.map(& &1.id),
            anti_groups: band.trait_groups |> Targets.anti_groups() |> Enum.map(& &1.id)
          }
        end)
    }
  end

  defp editable(target) do
    if Targets.is_frozen?(target.id), do: {:error, :frozen_target}, else: :ok
  end

  defp require_ref(ref) do
    cond do
      ref in [nil, ""] -> {:error, :api_ref_required}
      ApiRef.valid?(ref) -> :ok
      true -> {:error, :invalid_api_ref}
    end
  end

  defp owner(%{"marketer_id" => id}) when id not in [nil, ""], do: {:ok, {:marketer, int(id)}}
  defp owner(%{"creator_id" => id}) when id not in [nil, ""], do: {:ok, {:creator, int(id)}}
  defp owner(%{"owner" => %{"marketer_id" => id}}), do: {:ok, {:marketer, int(id)}}
  defp owner(%{"owner" => %{"creator_id" => id}}), do: {:ok, {:creator, int(id)}}
  defp owner(_), do: {:error, :owner_required}

  defp owner_of(%{marketer_id: id}) when is_integer(id), do: {:marketer, id}
  defp owner_of(%{creator_id: id}) when is_integer(id), do: {:creator, id}

  defp dest_owner(%{"dest_marketer_id" => id}, _target) when id not in [nil, ""],
    do: {:marketer, int(id)}

  defp dest_owner(%{"dest_creator_id" => id}, _target) when id not in [nil, ""],
    do: {:creator, int(id)}

  defp dest_owner(_params, target), do: owner_of(target)

  defp owner_attrs({:marketer, id}), do: %{"marketer_id" => id}
  defp owner_attrs({:creator, id}), do: %{"creator_id" => id}

  defp same_owner?(%{marketer_id: id}, {:marketer, id}), do: true
  defp same_owner?(%{creator_id: id}, {:creator, id}), do: true
  defp same_owner?(_, _), do: false

  defp filter_owner(query, %{"marketer_id" => id}) when id not in [nil, ""] do
    where(query, [t], t.marketer_id == ^int(id))
  end

  defp filter_owner(query, %{"creator_id" => id}) when id not in [nil, ""] do
    where(query, [t], t.creator_id == ^int(id))
  end

  defp filter_owner(query, _), do: query

  defp filter_archived(query, value) when value in [true, "true", "1"] do
    where(query, [t], not is_nil(t.archived_at))
  end

  defp filter_archived(query, _), do: where(query, [t], is_nil(t.archived_at))

  defp filter_prefix(query, prefix) when is_binary(prefix) and prefix != "" do
    where(query, [t], like(t.api_ref, ^"#{prefix}%"))
  end

  defp filter_prefix(query, _), do: query

  defp int(id) when is_integer(id), do: id

  defp int(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp int(_), do: nil
end
