defmodule Qlarius.YouData.MeFiles do
  import Ecto.Query
  alias Qlarius.Accounts.Acknowledgements
  alias Qlarius.Accounts.{User, UserProxy}
  alias Qlarius.Repo
  alias Qlarius.Timezones
  alias Qlarius.YouData.MeFiles.{MeFile, MeFileTag}
  alias Qlarius.YouData.QualityConfirmations
  alias Qlarius.YouData.Surveys.SurveyQuestion
  alias Qlarius.YouData.Traits.Trait

  def me_file_for_user(user_id) do
    Repo.one(from mf in MeFile, where: mf.user_id == ^user_id)
  end

  def update_tag_display_mode(%MeFile{} = me_file, mode) when mode in ~w(tag list) do
    MeFile.update_tag_display_mode(me_file, mode)
  end

  def update_qai_preferences(%MeFile{} = me_file, attrs) do
    me_file
    |> MeFile.qai_preferences_changeset(attrs)
    |> Repo.update()
  end

  def is_initialized?(%MeFile{} = me_file) do
    has_sex? = has_tag_with_parent_trait?(me_file.id, 1)
    has_age? = has_tag_with_parent_trait?(me_file.id, 93)
    has_birthdate? = not is_nil(me_file.date_of_birth)

    has_sex? && has_age? && has_birthdate?
  end

  defp has_tag_with_parent_trait?(me_file_id, parent_trait_id) do
    query =
      from mt in MeFileTag,
        join: t in Trait,
        on: mt.trait_id == t.id,
        where: mt.me_file_id == ^me_file_id and t.parent_trait_id == ^parent_trait_id,
        limit: 1

    case Repo.one(query) do
      nil -> false
      _ -> true
    end
  end

  def calculate_age(date_of_birth, today \\ Date.utc_today())

  def calculate_age(date_of_birth, _today) when is_nil(date_of_birth), do: nil

  def calculate_age(%Date{} = date_of_birth, %Date{} = today) do
    years = today.year - date_of_birth.year

    if today.month < date_of_birth.month ||
         (today.month == date_of_birth.month && today.day < date_of_birth.day) do
      years - 1
    else
      years
    end
  end

  def get_age_trait_for_age(age) when is_integer(age) do
    require Logger

    trait_name = Integer.to_string(age)

    Logger.debug("Looking for age trait with parent_trait_id=93 and trait_name=#{trait_name}")

    result =
      Repo.one(
        from t in Trait,
          where: t.parent_trait_id == 93 and t.trait_name == ^trait_name,
          limit: 1
      )

    Logger.debug("Age trait result: #{inspect(result)}")
    result
  end

  @age_tag_batch_size 500

  def update_age_tags_for_birthdate(date, opts \\ []) do
    update_age_tags_for_birthdates(Date.range(date, date), opts)
  end

  def update_age_tags_for_birthdates(%Date.Range{} = dates, opts \\ []) do
    today = Keyword.get(opts, :reference_date, dates.last)

    age_traits =
      from(t in Trait, where: t.parent_trait_id == 93, select: {t.trait_name, t.id})
      |> Repo.all()
      |> Map.new()

    count =
      dates
      |> Enum.flat_map(&birthday_keys/1)
      |> Enum.uniq()
      |> Enum.reduce(0, fn {month, day}, count ->
        query =
          from(mf in MeFile,
            as: :me_file,
            where: fragment("EXTRACT(MONTH FROM ?)::integer", mf.date_of_birth) == ^month,
            where: fragment("EXTRACT(DAY FROM ?)::integer", mf.date_of_birth) == ^day,
            order_by: mf.id,
            limit: @age_tag_batch_size,
            select: map(mf, [:id, :user_id, :date_of_birth])
          )
          |> filter_age_tag_zones(opts[:zones])

        query = if ids = opts[:user_ids], do: where(query, [mf], mf.user_id in ^ids), else: query
        update_age_batches(query, today, age_traits, count)
      end)

    {:ok, count}
  end

  defp birthday_keys(%Date{month: 3, day: 1} = date) do
    if Date.leap_year?(date), do: [{3, 1}], else: [{3, 1}, {2, 29}]
  end

  defp birthday_keys(date), do: [{date.month, date.day}]

  defp filter_age_tag_zones(query, nil), do: query

  defp filter_age_tag_zones(query, zones) do
    # Resolve only the birthday candidate's owner. A proxy with an unset owner
    # zone uses Pacific, so fall back on the user ID, not on the timezone.
    owner =
      from up in UserProxy,
        where: up.proxy_user_id == parent_as(:me_file).user_id,
        order_by: [desc_nulls_last: up.active, desc: up.id],
        limit: 1,
        select: %{id: up.true_user_id}

    query =
      from mf in query,
        left_lateral_join: proxy in subquery(owner),
        on: true,
        join: user in User,
        on: user.id == coalesce(proxy.id, mf.user_id)

    if Timezones.pacific() in zones do
      other_zones = Timezones.age_tag_zones() -- zones
      where(query, [mf, proxy, user], is_nil(user.timezone) or user.timezone not in ^other_zones)
    else
      where(query, [mf, proxy, user], user.timezone in ^zones)
    end
  end

  defp update_age_batches(query, today, age_traits, count, after_id \\ nil) do
    page = if after_id, do: where(query, [mf], mf.id > ^after_id), else: query
    batch = Repo.all(page)
    updated = count + update_age_batch(batch, today, age_traits)

    if length(batch) == @age_tag_batch_size do
      update_age_batches(query, today, age_traits, updated, List.last(batch).id)
    else
      updated
    end
  end

  defp update_age_batch([], _today, _age_traits), do: 0

  defp update_age_batch(batch, today, age_traits) do
    ids = Enum.map(batch, & &1.id)

    existing =
      from(mt in MeFileTag,
        join: t in Trait,
        on: mt.trait_id == t.id,
        where: mt.me_file_id in ^ids and t.parent_trait_id == 93,
        select: {mt.me_file_id, mt.trait_id}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Enum.count(batch, fn mf ->
      age = mf.date_of_birth |> calculate_age(today) |> Integer.to_string()
      trait_id = age_traits[age]
      current_ids = Map.get(existing, mf.id, [])

      if trait_id && current_ids != [trait_id] do
        replace_age_tag(mf, age, trait_id, current_ids)
        true
      else
        false
      end
    end)
  end

  defp replace_age_tag(mf, age, trait_id, current_ids) do
    Repo.transaction(fn ->
      from(mt in MeFileTag, where: mt.me_file_id == ^mf.id and mt.trait_id in ^current_ids)
      |> Repo.delete_all()

      %MeFileTag{}
      |> MeFileTag.changeset(%{
        me_file_id: mf.id,
        trait_id: trait_id,
        tag_value: age,
        added_by: mf.user_id,
        modified_by: mf.user_id
      })
      |> Repo.insert!()

      QualityConfirmations.clear_for_parent(mf.id, 93)
      deleted_ids = Enum.reject(current_ids, &(&1 == trait_id))

      %{me_file_id: mf.id, deleted_trait_ids: deleted_ids}
      |> Qlarius.Jobs.SyncMeFileToTargetPopulationsWorker.new()
      |> Oban.insert!()
    end)

    broadcast_tag_stats(mf.id)
  end

  def me_file_tags_with_parent_traits_and_categories(me_file_id) do
    Repo.all(
      from mt in MeFileTag,
        join: t in Trait,
        on: mt.trait_id == t.id,
        left_join: parent_t in Trait,
        on: t.parent_trait_id == parent_t.id,
        where: mt.me_file_id == ^me_file_id,
        preload: [trait: [:trait_category, parent_trait: :trait_category]]
    )
  end

  def me_file_tag_map_by_category_trait_tag(me_file_id) do
    raw_tag_map = me_file_tags_with_parent_traits_and_categories(me_file_id)
    # me_file = Repo.get!(MeFile, me_file_id)

    result =
      raw_tag_map
      |> unique_categories_in_display_order()
      |> add_parent_traits_to_categories(raw_tag_map)
      |> add_tags_to_parent_traits(raw_tag_map)

    add_birthdate_tag_to_result(result, me_file_id)
  end

  @doc """
  Tag values on file for these parent traits, each list in the children's
  display order. A parent with no tags is absent.
  """
  def tag_values_by_parent(_me_file_id, []), do: %{}

  def tag_values_by_parent(me_file_id, parent_ids) when is_list(parent_ids) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: mt.trait_id == t.id,
      where: mt.me_file_id == ^me_file_id and t.parent_trait_id in ^parent_ids,
      order_by: [asc: t.display_order, asc: t.trait_name],
      select: {t.parent_trait_id, t.trait_name}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc "Tags on file for one parent as `{trait_id, name}`, without a saved Skip."
  def real_tags(me_file_id, parent_id) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: mt.trait_id == t.id,
      where: mt.me_file_id == ^me_file_id and t.parent_trait_id == ^parent_id,
      where: t.is_skipped_tag == false,
      order_by: [asc: t.display_order, asc: t.trait_name],
      select: {t.id, t.trait_name}
    )
    |> Repo.all()
  end

  @doc "The skip answer on file for one parent, by name, or nil."
  def skipped_tag(me_file_id, parent_id) do
    Repo.one(
      from mt in MeFileTag,
        join: t in Trait,
        on: mt.trait_id == t.id,
        where: mt.me_file_id == ^me_file_id and t.parent_trait_id == ^parent_id,
        where: t.is_skipped_tag == true,
        limit: 1,
        select: t.trait_name
    )
  end

  @doc "True while a saved change is still being matched to sponsors and content."
  def matching_in_progress?(me_file_id) do
    workers =
      Enum.map(
        [
          Qlarius.Jobs.SyncMeFileToTargetPopulationsWorker,
          Qlarius.Jobs.ReconcileOffersForMeFileWorker
        ],
        &inspect/1
      )

    Repo.exists?(
      from j in Oban.Job,
        where: j.worker in ^workers,
        where: j.state in ["available", "scheduled", "executing", "retryable"],
        where: fragment("? @> ?", j.args, ^%{me_file_id: me_file_id})
    )
  end

  @doc """
  Search terms and meta tags for these traits, keyed by trait id.
  Unknown ids are absent.
  """
  def search_fields_by_ids([]), do: %{}

  def search_fields_by_ids(trait_ids) when is_list(trait_ids) do
    from(t in Trait,
      where: t.id in ^trait_ids,
      select: {t.id, t.search_terms, t.meta_1, t.meta_2, t.meta_3}
    )
    |> Repo.all()
    |> Map.new(fn {id, terms, meta_1, meta_2, meta_3} ->
      metas =
        [meta_1, meta_2, meta_3]
        |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))

      {id, %{terms: terms || [], metas: metas}}
    end)
  end

  @doc "Which of these effective (parent) trait ids carry tags on this MeFile."
  def tagged_parent_trait_ids(_me_file_id, []), do: MapSet.new()

  def tagged_parent_trait_ids(me_file_id, trait_ids) when is_list(trait_ids) do
    Repo.all(
      from mt in MeFileTag,
        join: t in Trait,
        on: mt.trait_id == t.id,
        where: mt.me_file_id == ^me_file_id and coalesce(t.parent_trait_id, t.id) in ^trait_ids,
        select: coalesce(t.parent_trait_id, t.id),
        distinct: true
    )
    |> MapSet.new()
  end

  def existing_tags_per_parent_trait(me_file_id, parent_trait_id) do
    Repo.all(
      from mt in MeFileTag,
        join: t in Trait,
        on: mt.trait_id == t.id,
        left_join: parent_t in Trait,
        on: t.parent_trait_id == parent_t.id,
        where: mt.me_file_id == ^me_file_id and parent_t.id == ^parent_trait_id,
        preload: [trait: [:trait_category, :parent_trait]]
    )
  end

  @rapid_reversal_minutes 10

  def create_replace_mefile_tags(me_file_id, parent_trait_id, child_trait_ids, user_id)
      when is_list(child_trait_ids) do
    create_replace_mefile_tags(me_file_id, parent_trait_id, child_trait_ids, user_id, %{})
  end

  def create_replace_mefile_tags(
        me_file_id,
        parent_trait_id,
        child_trait_ids,
        user_id,
        id_to_name_map
      )
      when is_list(child_trait_ids) and is_map(id_to_name_map) do
    child_trait_ids = child_trait_ids |> normalize_child_ids() |> Enum.uniq()

    result =
      Repo.transaction(fn ->
        # Resolve the actual parents and skip flags before touching existing tags.
        answers =
          Repo.all(
            from t in Trait,
              join: parent in assoc(t, :parent_trait),
              where: t.id in ^child_trait_ids and parent.id == ^parent_trait_id,
              select: {t.id, t.trait_name, t.is_skipped_tag, parent.sensitivity_score},
              lock: "FOR SHARE"
          )

        if length(answers) != length(child_trait_ids), do: Repo.rollback(:invalid_trait_answer)

        sensitive? =
          Enum.any?(answers, fn {_, _, skip, score} ->
            score > 0 and skip != true
          end)

        if sensitive? and not Acknowledgements.accepted?(me_file_id) do
          Repo.rollback(:sensitivity_notice_required)
        end

        {_count, replaced} =
          from(mt in MeFileTag,
            join: t in Trait,
            on: mt.trait_id == t.id,
            where: mt.me_file_id == ^me_file_id and t.parent_trait_id == ^parent_trait_id,
            select: {mt.trait_id, mt.added_date}
          )
          |> Repo.delete_all()

        trait_names = Map.new(answers, fn {id, name, _, _} -> {id, name} end)

        Enum.each(child_trait_ids, fn child_id ->
          %MeFileTag{}
          |> MeFileTag.changeset(%{
            me_file_id: me_file_id,
            trait_id: child_id,
            tag_value: label_for_child(id_to_name_map, child_id, trait_names),
            added_by: user_id,
            modified_by: user_id
          })
          |> Repo.insert!()
        end)

        replaced
      end)

    case result do
      {:ok, replaced} ->
        measure_save(replaced, child_trait_ids)
        QualityConfirmations.clear_for_parent(me_file_id, parent_trait_id)
        finish_tag_save(me_file_id, parent_trait_id)

      {:error, _} = error ->
        error
    end
  end

  # Swapping a fresh answer for another is the sign of someone trying answers
  # for offers. Counted without saying whose tag it was, or which.
  defp measure_save(replaced, child_trait_ids) do
    recent = NaiveDateTime.add(NaiveDateTime.utc_now(), -@rapid_reversal_minutes, :minute)

    reversed? =
      Enum.any?(replaced, fn {id, added} ->
        id not in child_trait_ids and NaiveDateTime.compare(added, recent) == :gt
      end)

    :telemetry.execute(
      [:qlarius, :tagging, :save],
      %{count: 1, rapid_reversal: if(reversed?, do: 1, else: 0)},
      %{}
    )
  end

  defp finish_tag_save(me_file_id, parent_trait_id) do
    Qlarius.Jobs.SyncMeFileToTargetPopulationsWorker.new(%{me_file_id: me_file_id})
    |> Oban.insert()

    # Answering a trait resolves any pending assistant suggestion for it,
    # regardless of which surface the user answered through.
    Qlarius.MeCP.Suggestions.accept_pending_for_trait(me_file_id, parent_trait_id)
    broadcast_tag_stats(me_file_id)
    broadcast_tag_change(me_file_id, parent_trait_id)
    Qlarius.Qai.Onboarding.maybe_schedule_essentials_check(me_file_id)

    :ok
  end

  @doc """
  Stamps the current tags of an effective trait with a capture-surface context
  (`add_source_context` is analytics, not provenance: the user authored the
  tags either way). Called after a delete-and-rewrite, so it covers exactly
  the rows just written.
  """
  def set_tags_source_context(me_file_id, parent_trait_id, context) when is_binary(context) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: mt.trait_id == t.id,
      where: mt.me_file_id == ^me_file_id and t.parent_trait_id == ^parent_trait_id
    )
    |> Repo.update_all(set: [add_source_context: context])
  end

  def delete_mefile_tags(me_file_id, parent_trait_id, child_trait_ids) do
    child_trait_ids = List.wrap(child_trait_ids)

    result =
      Repo.transaction(fn ->
        child_trait_ids =
          Enum.map(child_trait_ids, fn
            id when is_binary(id) -> String.to_integer(id)
            id -> id
          end)

        parent_trait_id =
          case parent_trait_id do
            id when is_binary(id) -> String.to_integer(id)
            id -> id
          end

        all_trait_ids_to_delete = [parent_trait_id | child_trait_ids]

        from(mt in MeFileTag,
          where: mt.me_file_id == ^me_file_id and mt.trait_id == ^parent_trait_id
        )
        |> Repo.delete_all()

        {child_deleted_count, _} =
          from(mt in MeFileTag,
            where: mt.me_file_id == ^me_file_id and mt.trait_id in ^child_trait_ids
          )
          |> Repo.delete_all()

        {child_deleted_count, all_trait_ids_to_delete}
      end)

    case result do
      {:ok, {_count, deleted_trait_ids}} ->
        QualityConfirmations.clear_for_parent(me_file_id, parent_trait_id)

        Qlarius.Jobs.SyncMeFileToTargetPopulationsWorker.new(%{
          me_file_id: me_file_id,
          deleted_trait_ids: deleted_trait_ids
        })
        |> Oban.insert()

        broadcast_tag_stats(me_file_id)
        broadcast_tag_change(me_file_id, hd(deleted_trait_ids))

        :ok

      {:error, _} ->
        :ok
    end
  end

  defp broadcast_tag_stats(me_file_id) do
    Qlarius.Wallets.MeFileStatsBroadcaster.broadcast_stats_updated(me_file_id)
  end

  def subscribe_to_tags(me_file_id) do
    Phoenix.PubSub.subscribe(Qlarius.PubSub, "me_file_tags:#{me_file_id}")
  end

  defp broadcast_tag_change(me_file_id, parent_id) do
    Phoenix.PubSub.broadcast_from(
      Qlarius.PubSub,
      self(),
      "me_file_tags:#{me_file_id}",
      {:me_file_tags_changed, parent_id}
    )
  end

  # The MeFile editor passes labels for children it has loaded. Zip parents do
  # not load their children, so that map is empty and the zip must come from
  # the trait name.
  def prepare_child_ids(ids, _parent_trait_id) when is_list(ids) do
    normalize_child_ids(ids)
  end

  defp normalize_child_ids(ids) do
    Enum.map(ids, fn
      id when is_binary(id) -> String.to_integer(id)
      id -> id
    end)
  end

  defp label_for_child(id_to_name_map, child_id, trait_names) do
    present_label(Map.get(id_to_name_map, child_id)) ||
      present_label(Map.get(id_to_name_map, to_string(child_id))) ||
      Map.get(trait_names, child_id)
  end

  defp present_label(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present_label(_), do: nil

  def parent_trait_with_tags_for_mefile(me_file_id, parent_trait_id) do
    parent = Repo.get!(Trait, parent_trait_id)

    tags =
      Repo.all(
        from mt in MeFileTag,
          join: t in Trait,
          on: mt.trait_id == t.id,
          where: mt.me_file_id == ^me_file_id and t.parent_trait_id == ^parent_trait_id,
          order_by: [asc: t.display_order, asc: t.trait_name],
          select: {t.id, t.trait_name, t.display_order}
      )

    {parent.id, parent.trait_name, parent.display_order, tags}
  end

  def get_answered_survey_question_ids(me_file_id) do
    query =
      from sq in SurveyQuestion,
        join: mft in MeFileTag,
        on: mft.me_file_id == ^me_file_id,
        join: t in Trait,
        on: mft.trait_id == t.id,
        where:
          t.parent_trait_id == sq.trait_id or
            t.id == sq.trait_id,
        select: sq.id,
        distinct: true

    Repo.all(query)
  end

  # The catalog files a parent under its own category. Children created before
  # that category moved can still carry the old one, so grouping follows the
  # parent and uses the tag's own category only when the parent has none.
  defp grouping_category(%{trait: %{parent_trait: %{trait_category: %{id: id} = category}}})
       when not is_nil(id),
       do: category

  defp grouping_category(%{trait: %{trait_category: %{id: id} = category}}) when not is_nil(id),
    do: category

  defp grouping_category(_), do: nil

  defp unique_categories_in_display_order(me_file_tags) do
    me_file_tags
    |> Enum.reduce(%{}, fn me_file_tag, acc ->
      case grouping_category(me_file_tag) do
        nil ->
          acc

        category ->
          Map.put(acc, category.id, {category.id, category.name, category.display_order})
      end
    end)
    |> Map.values()
    |> Enum.sort_by(fn {_id, name, display_order} -> [display_order, name] end)
  end

  defp add_parent_traits_to_categories(new_tag_map, raw_tag_map) do
    new_tag_map
    |> Enum.map(fn category ->
      # Get all parent traits for this category from raw_tag_map
      parent_traits =
        raw_tag_map
        |> Enum.filter(fn me_file_tag ->
          {id, _, _} = category
          match?(%{id: ^id}, grouping_category(me_file_tag))
        end)
        |> Enum.map(fn me_file_tag ->
          trait = me_file_tag.trait
          # Use parent trait if exists, otherwise the trait itself
          parent_trait = trait.parent_trait || trait
          {parent_trait.id, parent_trait.trait_name, parent_trait.display_order}
        end)
        # Remove duplicates
        |> Enum.uniq_by(fn {id, _, _} -> id end)
        # Sort by display_order
        |> Enum.sort_by(fn {_, _, display_order} -> display_order end)

      {category, parent_traits}
    end)
    |> Map.new()
  end

  defp add_tags_to_parent_traits(new_tag_map, raw_tag_map) do
    new_tag_map
    |> Enum.map(fn {category, parent_traits} ->
      parent_traits_with_tags =
        Enum.map(parent_traits, fn {id, name, display_order} ->
          tags =
            raw_tag_map
            |> Enum.filter(fn me_file_tag ->
              trait = me_file_tag.trait
              parent = trait.parent_trait || nil
              parent && parent.id == id
            end)
            |> Enum.map(fn me_file_tag ->
              if me_file_tag.trait.parent_trait do
                {me_file_tag.trait.id, me_file_tag.trait.trait_name,
                 me_file_tag.trait.display_order}
              else
                {me_file_tag.trait.id, me_file_tag.tag_value, me_file_tag.trait.display_order}
              end
            end)
            |> Enum.sort_by(fn {_id, name, display_order} -> [display_order, name] end)

          {id, name, display_order, tags}
        end)
        |> Enum.sort_by(fn {_id, name, display_order, _tags} -> [display_order, name] end)

      {category, parent_traits_with_tags}
    end)
    |> Enum.sort_by(fn {{_id, name, display_order}, _parent_traits} ->
      [display_order, name]
    end)
  end

  defp add_birthdate_tag_to_result(result, me_file_id) do
    me_file = Repo.get!(MeFile, me_file_id)

    case me_file.date_of_birth do
      nil ->
        result

      date_of_birth ->
        formatted_date = Calendar.strftime(date_of_birth, "%b %d, %Y")

        birthdate_parent = {-1, "Birthdate", 0, [{-1, formatted_date, 0}]}

        category_1_found = Enum.any?(result, fn {{category_id, _, _}, _} -> category_id == 1 end)

        updated_result =
          if category_1_found do
            Enum.map(result, fn {{category_id, category_name, category_display_order},
                                 parent_traits} ->
              if category_id == 1 do
                updated_parent_traits =
                  [birthdate_parent | parent_traits]
                  |> Enum.sort_by(fn {_id, _name, display_order, _tags} -> display_order end)

                {{category_id, category_name, category_display_order}, updated_parent_traits}
              else
                {{category_id, category_name, category_display_order}, parent_traits}
              end
            end)
          else
            general_category = {{1, "General", 0}, [birthdate_parent]}

            [general_category | result]
            |> Enum.sort_by(fn {{_id, _name, display_order}, _parent_traits} -> display_order end)
          end

        updated_result
    end
  end
end
