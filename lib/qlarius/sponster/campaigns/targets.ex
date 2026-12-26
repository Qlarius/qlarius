defmodule Qlarius.Sponster.Campaigns.Targets do
  import Ecto.Query
  alias Qlarius.Repo
  alias Qlarius.Accounts.{Authz, Marketer, Marketers, Scope}
  alias Qlarius.Creators
  alias Qlarius.Creators.Creator

  alias Qlarius.Sponster.Campaigns.{
    AgeGate,
    BandMatch,
    Target,
    TargetBand,
    TargetBandTraitGroup,
    TargetPrerequisites,
    TraitGroup,
    TraitGroupTrait
  }

  def list_targets_for_marketer(marketer_id),
    do: list_targets_for_owner({:marketer, marketer_id})

  def list_archived_targets_for_marketer(marketer_id),
    do: list_targets_for_owner({:marketer, marketer_id}, archived: true)

  def list_targets_for_owner(owner, opts \\ []) do
    from(t in Target,
      order_by: [desc: t.created_at],
      preload: [target_bands: [:trait_groups]]
    )
    |> owner_filter(owner)
    |> archived_filter(Keyword.get(opts, :archived, false))
    |> Repo.all()
    |> Enum.map(&add_target_stats/1)
  end

  defp archived_filter(query, true), do: where(query, [t], not is_nil(t.archived_at))
  defp archived_filter(query, false), do: where(query, [t], is_nil(t.archived_at))

  def get_target_for_marketer!(id, marketer_id),
    do: get_target_for_owner!(id, {:marketer, marketer_id})

  def get_target_for_owner!(id, owner) do
    from(t in Target,
      where: t.id == ^id,
      preload: [target_bands: [trait_groups: [], target_band_trait_groups: []]]
    )
    |> owner_filter(owner)
    |> Repo.one!()
    |> add_target_stats()
  end

  defp owner_filter(query, {:marketer, id}), do: from(t in query, where: t.marketer_id == ^id)
  defp owner_filter(query, {:creator, id}), do: from(t in query, where: t.creator_id == ^id)

  def create_target(attrs) do
    %Target{}
    |> Target.changeset(attrs)
    |> Repo.insert()
  end

  def update_target(%Target{} = target, attrs) do
    target
    |> Target.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a target with its bands, band trait group links and population.

  Refused once any campaign has referenced the target, active or not: bids,
  offers and ad events point at its bands without foreign keys, so deleting
  would silently orphan billing history. Archive those instead.
  """
  def delete_target(%Target{} = target) do
    if used_in_campaign?(target.id) do
      {:error, :used_in_campaign}
    else
      Repo.transaction(fn ->
        band_ids = from(tb in TargetBand, where: tb.target_id == ^target.id, select: tb.id)

        Repo.delete_all(
          from(tp in Qlarius.Sponster.Campaigns.TargetPopulation,
            where: tp.target_band_id in subquery(band_ids)
          )
        )

        Repo.delete_all(
          from(tbtg in TargetBandTraitGroup, where: tbtg.target_band_id in subquery(band_ids))
        )

        Repo.delete_all(from(tb in TargetBand, where: tb.target_id == ^target.id))

        case Repo.delete(target) do
          {:ok, target} -> target
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)
    end
  end

  def archive_target(%Target{} = target) do
    if is_frozen?(target.id) do
      {:error, :in_live_campaign}
    else
      target
      |> Ecto.Changeset.change(archived_at: NaiveDateTime.utc_now(:second))
      |> Repo.update()
    end
  end

  def unarchive_target(%Target{} = target) do
    target
    |> Ecto.Changeset.change(archived_at: nil)
    |> Repo.update()
  end

  def used_in_campaign?(target_id) do
    from(c in Qlarius.Sponster.Campaigns.Campaign, where: c.target_id == ^target_id)
    |> Repo.exists?()
  end

  def create_bullseye_band(target_id, attrs \\ %{}) do
    attrs =
      attrs
      |> Map.put("target_id", target_id)
      |> Map.put("is_bullseye", "1")

    %TargetBand{}
    |> TargetBand.changeset(attrs)
    |> Repo.insert()
  end

  def get_bullseye_for_target(target_id) do
    from(tb in TargetBand,
      where: tb.target_id == ^target_id and tb.is_bullseye == "1",
      preload: [:trait_groups]
    )
    |> Repo.one()
  end

  def get_target_band!(id) do
    from(tb in TargetBand,
      where: tb.id == ^id,
      preload: [:trait_groups, :target]
    )
    |> Repo.one!()
  end

  @doc """
  Adds a group to a band.

  Refused when the group is already on the target (`scope: :band` relaxes this
  to the band alone, for attaching one group to several rings), when an
  Anti-Trait Group would be the band's only group (`:include_group_required`),
  or when the group shares a trait with a group of the opposite role already on
  the band (`:trait_in_both_roles`), since that would admit and remove the same
  people.
  """
  def add_trait_group_to_band(band_id, trait_group_id, opts \\ []) do
    with {:ok, [link]} <- change_trait_groups_on_band(band_id, [trait_group_id], [], opts) do
      {:ok, link}
    end
  end

  def change_trait_groups_on_band(band_id, add_ids, remove_ids, opts \\ []) do
    TargetPrerequisites.transaction(fn ->
      band = get_target_band!(band_id) |> Repo.preload(trait_groups: :traits)
      kept = Enum.reject(band.trait_groups, &(&1.id in remove_ids))

      additions =
        Enum.map(Enum.uniq(add_ids), &Repo.get!(TraitGroup, &1)) |> Repo.preload(:traits)

      groups = kept ++ additions

      with :ok <- check_group_additions(band, kept, additions, opts),
           :ok <- check_include_exists(groups),
           :ok <- TargetPrerequisites.validate_bands([%{band | trait_groups: groups}]),
           :ok <- check_updated_band_age_gate(band, groups, remove_ids) do
        from(link in TargetBandTraitGroup,
          where: link.target_band_id == ^band_id and link.trait_group_id in ^remove_ids
        )
        |> Repo.delete_all()

        links = Enum.map(additions, &insert_band_group!(band_id, &1.id))
        {:ok, links}
      end
    end)
  end

  defp check_group_additions(band, kept, additions, opts) do
    Enum.reduce_while(additions, {:ok, kept}, fn group, {:ok, groups} ->
      cond do
        (Keyword.get(opts, :scope, :target) == :target and
           group_on_target?(band.target_id, group.id)) or Enum.any?(groups, &(&1.id == group.id)) ->
          {:halt, {:error, :trait_group_already_in_target}}

        (overlap = opposite_role_overlap(groups, group)) != [] ->
          {:halt, {:error, {:trait_in_both_roles, overlap}}}

        true ->
          {:cont, {:ok, [group | groups]}}
      end
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp check_include_exists(groups) do
    if include_groups(groups) == [] and anti_groups(groups) != [],
      do: {:error, :include_group_required},
      else: :ok
  end

  defp check_updated_band_age_gate(band, groups, remove_ids) do
    if remove_ids == [] do
      :ok
    else
      proposed_bands =
        band.target_id
        |> get_bands_for_target()
        |> Enum.map(fn b -> if b.id == band.id, do: %{b | trait_groups: groups}, else: b end)

      AgeGate.check_campaigns_using_target(band.target_id, proposed_bands)
    end
  end

  defp insert_band_group!(band_id, trait_group_id) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    insert!(%TargetBandTraitGroup{}, %{
      target_band_id: band_id,
      trait_group_id: trait_group_id,
      created_at: now,
      updated_at: now
    })
  end

  defp group_on_target?(target_id, trait_group_id) do
    from(tbtg in TargetBandTraitGroup,
      join: tb in TargetBand,
      on: tbtg.target_band_id == tb.id,
      where: tb.target_id == ^target_id and tbtg.trait_group_id == ^trait_group_id
    )
    |> Repo.exists?()
  end

  @doc """
  Trait ids `group` shares with groups of the opposite role in `groups`.
  """
  def opposite_role_overlap(groups, group) do
    group = Repo.preload(group, :traits)
    mine = MapSet.new(group.traits, & &1.id)

    groups
    |> Enum.reject(&(&1.role == group.role))
    |> Repo.preload(:traits)
    |> Enum.flat_map(& &1.traits)
    |> Enum.map(& &1.id)
    |> Enum.filter(&MapSet.member?(mine, &1))
    |> Enum.uniq()
  end

  def include_groups(groups), do: Enum.reject(groups, &TraitGroup.anti?/1)
  def anti_groups(groups), do: Enum.filter(groups, &TraitGroup.anti?/1)

  @doc """
  Removes a group from a band. The last include group cannot leave while
  Anti-Trait Groups remain, since a band of only anti-groups matches nobody.
  """
  def remove_trait_group_from_band(band_id, trait_group_id) do
    with {:ok, _} <- change_trait_groups_on_band(band_id, [], [trait_group_id]),
         do: {:ok, :removed}
  end

  def create_outer_band(target_id, excluded_trait_group_ids) do
    TargetPrerequisites.transaction(fn ->
      create_outer_band_locked(target_id, List.wrap(excluded_trait_group_ids))
    end)
  end

  defp create_outer_band_locked(target_id, excluded_trait_group_ids) do
    existing_bands = get_bands_for_target(target_id)
    outermost_band = outermost_band(existing_bands)

    if !outermost_band do
      {:error, :no_bands_exist}
    else
      kept_groups = Enum.reject(outermost_band.trait_groups, &(&1.id in excluded_trait_group_ids))
      trait_group_ids = Enum.map(kept_groups, & &1.id)
      current_ids = Enum.map(outermost_band.trait_groups, & &1.id)

      cond do
        Enum.any?(excluded_trait_group_ids, &(&1 not in current_ids)) ->
          {:error, :band_drop_mismatch}

        trait_group_ids == [] ->
          {:error, :cannot_create_empty_band}

        include_groups(kept_groups) == [] ->
          {:error, :include_group_required}

        true ->
          proposed_band =
            %{id: nil, target_id: target_id, is_bullseye: "0", trait_groups: kept_groups}

          with :ok <- TargetPrerequisites.validate_bands([proposed_band]),
               :ok <-
                 AgeGate.check_campaigns_using_target(
                   target_id,
                   existing_bands ++ [proposed_band]
                 ) do
            {:ok, new_band} =
              %TargetBand{}
              |> TargetBand.changeset(%{
                target_id: target_id,
                is_bullseye: "0",
                user_created_by: outermost_band.user_created_by
              })
              |> Repo.insert()

            now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

            associations =
              Enum.map(trait_group_ids, fn tg_id ->
                %{
                  target_band_id: new_band.id,
                  trait_group_id: tg_id,
                  created_at: now,
                  updated_at: now
                }
              end)

            Repo.insert_all(TargetBandTraitGroup, associations)

            {:ok, new_band}
          end
      end
    end
  end

  def delete_outermost_band(target_id) do
    outermost_band = get_outermost_band(target_id)

    if !outermost_band do
      {:error, :no_bands_to_delete}
    else
      if outermost_band.is_bullseye == "1" do
        {:error, :cannot_delete_bullseye}
      else
        Repo.delete(outermost_band)
      end
    end
  end

  def get_bands_for_target(target_id, opts \\ []) do
    associations = if opts[:groups_only], do: [:trait_groups], else: [trait_groups: [:traits]]

    from(tb in TargetBand,
      where: tb.target_id == ^target_id,
      preload: ^associations
    )
    |> Repo.all()
    |> sort_bands_by_trait_count()
  end

  def get_outermost_band(target_id) do
    target_id |> get_bands_for_target() |> outermost_band()
  end

  @doc """
  The least restrictive of an already loaded band list, or nil when empty.
  """
  def outermost_band(bands) when is_list(bands) do
    Enum.min_by(bands, &restrictiveness/1, fn -> nil end)
  end

  @doc """
  How narrow a band is: include groups first, since each one is another
  requirement, then Anti-Trait Groups, since each one removes more people.
  Rings are ordered by this, bullseye first.
  """
  def restrictiveness(band) do
    {length(include_groups(band.trait_groups)), length(anti_groups(band.trait_groups))}
  end

  def get_available_trait_groups_for_target(target_id, owner) when is_integer(owner) do
    get_available_trait_groups_for_target(target_id, {:marketer, owner})
  end

  def get_available_trait_groups_for_target(target_id, {:marketer, id}) do
    available_trait_groups_query(target_id, {:marketer, id})
  end

  def get_available_trait_groups_for_target(target_id, {:creator, id}) do
    available_trait_groups_query(target_id, {:creator, id})
  end

  defp available_trait_groups_query(target_id, owner) do
    used_trait_group_ids =
      from(tbtg in TargetBandTraitGroup,
        join: tb in TargetBand,
        on: tbtg.target_band_id == tb.id,
        where: tb.target_id == ^target_id,
        select: tbtg.trait_group_id
      )
      |> Repo.all()

    from(tg in TraitGroup,
      where: is_nil(tg.deactivated_at),
      where: tg.id not in ^used_trait_group_ids,
      order_by: [asc: tg.title],
      preload: [:traits]
    )
    |> owner_filter(owner)
    |> Repo.all()
  end

  def trigger_population(%Target{} = target) do
    {:ok, _target} = update_target(target, %{population_status: "populating"})

    {:ok, _job} =
      %{target_id: target.id}
      |> Qlarius.Jobs.PopulateTargetWorker.new(queue: :targets)
      |> Oban.insert()

    Qlarius.Jobs.RefreshTargetingSnapshotWorker.request()
  end

  @doc """
  Deep-copies a target into another organization.

  The receiving org gets its own `targets` row, its own bands, and its own
  `trait_groups` with the owner rewritten. Sharing trait-group rows across an
  org boundary would leak ownership, so this is never a structural share —
  same-org refinement, which *does* share groups, lives elsewhere.

  Authorized by access to **both** orgs, using the same admin-bypass rules as
  `Marketers.accessible_marketer!/2` and `Creators.accessible_creator!/2`.
  Attribution (`user_created_by`) records `Authz.acting_user_id/1`, not the
  bypass.

  `dest` is `{:marketer, id}` or `{:creator, id}`. Returns
  `{:ok, clone}`, `{:error, :unauthorized}`, `{:error, :same_org}`,
  `{:error, :foreign_trait_group}`, or `{:error, changeset}`.

  The clone is unpopulated. Pass `populate: true` to enqueue
  `PopulateTargetWorker` after the copy — the default is off so a caller that
  wants to inspect or further edit the structure is not racing a worker.
  """
  def clone_across_orgs(%Scope{} = scope, %Target{} = source, dest, opts \\ []) do
    source_owner = owner_tuple(source)
    dest_owner = normalize_dest(dest)

    with :ok <- authorize_owner(scope, source_owner),
         :ok <- authorize_owner(scope, dest_owner),
         :ok <- reject_same_org(source_owner, dest_owner) do
      created_by = Authz.acting_user_id(scope)
      title = Keyword.get(opts, :title, source.title)
      api_ref = Keyword.get(opts, :api_ref)

      case Repo.transaction(fn ->
             do_clone_across_orgs(source, dest_owner, title, api_ref, created_by)
           end) do
        {:ok, clone} ->
          if Keyword.get(opts, :populate, false), do: trigger_population(clone)
          {:ok, reload_clone(clone)}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp do_clone_across_orgs(source, dest_owner, title, api_ref, created_by) do
    TargetPrerequisites.lock_catalog!()
    source = Repo.preload(source, [target_bands: [trait_groups: :traits]], force: true)

    case TargetPrerequisites.validate_bands(source.target_bands) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end

    owner_attrs = owner_attrs(dest_owner)

    clone =
      insert!(
        %Target{},
        %{
          title: title,
          api_ref: api_ref,
          description: source.description,
          user_created_by: created_by,
          population_status: "not_populated"
        }
        |> Map.merge(owner_attrs)
      )

    group_id_map =
      source.target_bands
      |> Enum.flat_map(& &1.trait_groups)
      |> Enum.uniq_by(& &1.id)
      |> Map.new(fn group ->
        unless owned_by?(group, owner_tuple(source)) do
          Repo.rollback(:foreign_trait_group)
        end

        {group.id, clone_trait_group!(group, owner_attrs, created_by).id}
      end)

    Enum.each(source.target_bands, fn band ->
      cloned_band =
        insert!(%TargetBand{}, %{
          target_id: clone.id,
          is_bullseye: band.is_bullseye || "0",
          user_created_by: created_by
        })

      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      associations =
        Enum.map(band.trait_groups, fn group ->
          %{
            target_band_id: cloned_band.id,
            trait_group_id: Map.fetch!(group_id_map, group.id),
            created_at: now,
            updated_at: now
          }
        end)

      if associations != [], do: Repo.insert_all(TargetBandTraitGroup, associations)
    end)

    clone
  end

  defp clone_trait_group!(group, owner_attrs, created_by) do
    cloned =
      insert!(
        %TraitGroup{},
        %{
          title: group.title,
          description: group.description,
          parent_trait_id: group.parent_trait_id,
          role: group.role,
          user_created_by: created_by
        }
        |> Map.merge(owner_attrs)
      )

    for trait <- group.traits do
      insert!(%TraitGroupTrait{}, %{
        trait_group_id: cloned.id,
        trait_id: trait.id
      })
    end

    cloned
  end

  defp insert!(%schema{} = struct, attrs) do
    changeset = schema.changeset(struct, attrs)

    case Repo.insert(changeset) do
      {:ok, row} -> row
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp reload_clone(%Target{} = clone) do
    Repo.preload(clone, [target_bands: [trait_groups: :traits]], force: true)
  end

  defp normalize_dest({:marketer, id}) when is_integer(id), do: {:marketer, id}
  defp normalize_dest({:creator, id}) when is_integer(id), do: {:creator, id}

  defp owner_tuple(%{marketer_id: id, creator_id: nil}) when is_integer(id), do: {:marketer, id}
  defp owner_tuple(%{creator_id: id, marketer_id: nil}) when is_integer(id), do: {:creator, id}
  defp owner_tuple(%{marketer_id: id}) when is_integer(id), do: {:marketer, id}
  defp owner_tuple(%{creator_id: id}) when is_integer(id), do: {:creator, id}

  defp owner_attrs({:marketer, id}), do: %{marketer_id: id}
  defp owner_attrs({:creator, id}), do: %{creator_id: id}

  defp owned_by?(%{marketer_id: id}, {:marketer, id}), do: true
  defp owned_by?(%{creator_id: id}, {:creator, id}), do: true
  defp owned_by?(_group, _owner), do: false

  defp reject_same_org(owner, owner), do: {:error, :same_org}
  defp reject_same_org(_source, _dest), do: :ok

  # Mirrors `accessible_*!/2` without raising, so a LiveView can pattern-match
  # instead of rescuing. Admin bypass still reads `true_user` via `Authz.admin?/1`.
  defp authorize_owner(scope, {:marketer, id}) do
    reachable? =
      if Authz.admin?(scope) do
        Repo.exists?(from m in Marketer, where: m.id == ^id)
      else
        case Authz.acting_user_id(scope) do
          nil -> false
          user_id -> Marketers.user_has_marketer_access?(user_id, id)
        end
      end

    if reachable?, do: :ok, else: {:error, :unauthorized}
  end

  defp authorize_owner(scope, {:creator, id}) do
    reachable? =
      if Authz.admin?(scope) do
        Repo.exists?(from c in Creator, where: c.id == ^id)
      else
        case Authz.acting_user_id(scope) do
          nil -> false
          user_id -> Creators.user_has_creator_access?(user_id, id)
        end
      end

    if reachable?, do: :ok, else: {:error, :unauthorized}
  end

  defp add_target_stats(target) do
    bullseye = get_bullseye_for_target(target.id)

    bullseye_trait_groups =
      case bullseye do
        nil -> []
        bullseye -> bullseye.trait_groups
      end

    bullseye_count = length(bullseye_trait_groups)
    outer_band_count = length(target.target_bands) - if(bullseye_count > 0, do: 1, else: 0)

    total_population =
      from(tp in Qlarius.Sponster.Campaigns.TargetPopulation,
        join: tb in TargetBand,
        on: tp.target_band_id == tb.id,
        where: tb.target_id == ^target.id,
        select: count(tp.id, :distinct)
      )
      |> Repo.one()

    is_frozen = is_frozen?(target.id)
    used_in_campaign = is_frozen or used_in_campaign?(target.id)

    Map.merge(target, %{
      bullseye_trait_groups: bullseye_trait_groups,
      bullseye_trait_group_count: bullseye_count,
      outer_band_count: outer_band_count,
      total_population: total_population || 0,
      is_frozen: is_frozen,
      used_in_campaign: used_in_campaign
    })
  end

  defp sort_bands_by_trait_count(bands) do
    Enum.sort_by(bands, &restrictiveness/1, :desc)
  end

  def band_label(band, all_bands) do
    sorted_bands = sort_bands_by_trait_count(all_bands)

    if band.is_bullseye == "1" do
      "Bullseye"
    else
      index = Enum.find_index(sorted_bands, &(&1.id == band.id))

      if index do
        "Ring #{index}"
      else
        "Unknown"
      end
    end
  end

  @doc """
  Whether a target's band structure is locked against edits.

  Frozen if and only if a launched, still-active campaign references it, since
  bids are priced per band and re-shaping the rings under a running campaign
  would break billing integrity.

  This replaces the old rule of "any population row exists", which was only
  approximating the above. Two consequences, both intended: a content audience
  that drives discovery but no advertising stays editable, and a marketer target
  that was populated but never launched becomes editable again where it was
  previously stuck.
  """
  def is_frozen?(target_id) do
    from(c in Qlarius.Sponster.Campaigns.Campaign,
      where: c.target_id == ^target_id and not is_nil(c.launched_at) and is_nil(c.deactivated_at),
      limit: 1
    )
    |> Repo.exists?()
  end

  def depopulate_target(target_id) do
    from(tp in Qlarius.Sponster.Campaigns.TargetPopulation,
      join: tb in TargetBand,
      on: tp.target_band_id == tb.id,
      where: tb.target_id == ^target_id
    )
    |> Repo.delete_all()

    target = Repo.get!(Target, target_id)

    update_target(target, %{
      population_status: "not_populated",
      last_populated_at: nil
    })
  end

  @doc """
  MeFiles that hold a trait from every include group and none from any
  Anti-Trait Group among the given groups.

  This is the same match the population worker uses for a band, so a dry-run
  reach count and a later population agree. See `BandMatch`.
  """
  def me_file_ids_matching_groups(trait_group_ids) do
    BandMatch.me_file_ids_for_group_ids(trait_group_ids)
  end

  @doc """
  Reach for a band given its group ids: how many people the include groups
  admit, how many of those the Anti-Trait Groups remove, and the result.
  """
  def reach_for_groups(trait_group_ids) do
    {include_sets, anti_sets} = BandMatch.load_sets(trait_group_ids)
    included = length(BandMatch.me_file_ids({include_sets, []}))
    reach = length(BandMatch.me_file_ids({include_sets, anti_sets}))

    %{included: included, removed: included - reach, reach: reach}
  end

  @doc """
  Attaches an Anti-Trait Group to bands of a target. Defaults to every band;
  pass `band_ids:` to choose. Each band is checked with the usual rules and the
  first refusal stops the whole attach, so a partially applied anti-group never
  lands.
  """
  def attach_anti_group(target_id, trait_group_id, opts \\ []) do
    bands = get_bands_for_target(target_id)

    chosen =
      case Keyword.get(opts, :band_ids) do
        nil -> bands
        ids -> Enum.filter(bands, &(&1.id in ids))
      end

    cond do
      is_frozen?(target_id) ->
        {:error, :frozen_target}

      chosen == [] ->
        {:error, :no_bands_exist}

      true ->
        Repo.transaction(fn ->
          Enum.map(chosen, fn band ->
            case add_trait_group_to_band(band.id, trait_group_id, scope: :band) do
              {:ok, _} -> band.id
              {:error, reason} -> Repo.rollback(reason)
            end
          end)
        end)
    end
  end

  def get_band_population_counts(target_id) do
    from(tp in Qlarius.Sponster.Campaigns.TargetPopulation,
      join: tb in TargetBand,
      on: tp.target_band_id == tb.id,
      where: tb.target_id == ^target_id,
      group_by: tb.id,
      select: {tb.id, count(tp.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Converts matching_tags_snapshot from list format to tuple format for display.

  The snapshot is stored as nested lists in JSONB, but display functions like
  `trait_card` expect tuples. This converts:

  `[[parent_id, name, order, [[child_id, value, order]]]]`

  to:

  `[{parent_id, name, order, [{child_id, value, order}]}]`

  Handles various snapshot formats including:
  - `%{matching_tags_snapshot: %{"tags" => [...]}}`
  - `%{"tags" => [...]}`
  - Old format maps (returns empty list)
  """
  def snapshot_to_tuples(%{matching_tags_snapshot: %{"tags" => tags}})
      when is_list(tags) do
    convert_tags_to_tuples(tags)
  end

  def snapshot_to_tuples(%{"tags" => tags}) when is_list(tags) do
    convert_tags_to_tuples(tags)
  end

  def snapshot_to_tuples(%{"parent_trait_id" => _, "trait_id" => _, "trait_name" => _}) do
    []
  end

  def snapshot_to_tuples(_), do: []

  @doc """
  Label stored on a matching-tags snapshot.

  Survey answers keep their own `tag_value`. A blank `tag_value` falls back to
  the trait name, which is the zip code for Home Zip Code children.
  """
  def snapshot_label(%{tag_value: value, trait_name: trait_name}) do
    case value do
      text when is_binary(text) ->
        case String.trim(text) do
          "" -> trait_name
          trimmed -> trimmed
        end

      _ ->
        trait_name
    end
  end

  defp convert_tags_to_tuples(tags) do
    Enum.map(tags, fn
      [parent_id, name, order, children] when is_list(children) ->
        {parent_id, name, order, Enum.map(children, &List.to_tuple/1)}

      %{"parent_trait_id" => _, "trait_id" => _, "trait_name" => _} ->
        nil

      _ ->
        nil
    end)
    |> Enum.reject(&is_nil/1)
  end
end
