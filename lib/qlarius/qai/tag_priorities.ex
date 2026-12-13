defmodule Qlarius.Qai.TagPriorities do
  @moduledoc """
  Ranks unanswered MeFile traits by value to the user:
  1. Strong Start Essentials survey traits (`STRONG_START_SURVEY_ID`)
  2. Traits actively targeted by live Sponster campaigns (via include trait groups)
  3. Other active surveyed traits ordered by catalog display order

  Respects the active MeCP grant's `Scope` and never exposes advertiser or
  campaign identities — only which traits carry the highest matching value.
  """

  import Ecto.Query

  alias Qlarius.MeCP.Capsules.Scope
  alias Qlarius.Qai.TagIntegrity
  alias Qlarius.Qai.TagPolicy
  alias Qlarius.Repo

  alias Qlarius.Sponster.Campaigns.{
    Campaign,
    CampaignFilters,
    TargetBand,
    TargetBandTraitGroup,
    TraitGroup
  }

  alias Qlarius.System
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.Surveys
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.Traits.Trait

  @doc """
  Returns the configured onboarding essentials survey ID, or `nil` if unset.
  """
  def essentials_survey_id do
    System.get_global_variable_int("STRONG_START_SURVEY_ID", nil)
  end

  @doc """
  Returns the actual user-facing title/name of the designated onboarding survey
  from the `surveys` table (currently `"ESSENTIALS"`), never exposing the
  code-only `"STRONG_START"` variable prefix.
  """
  def essentials_survey_name(survey_id \\ essentials_survey_id())

  def essentials_survey_name(survey_id) when is_integer(survey_id) do
    case Repo.one(from s in Survey, where: s.id == ^survey_id, select: s.name) do
      name when is_binary(name) ->
        trimmed = String.trim(name)
        if trimmed == "", do: "ESSENTIALS", else: trimmed

      _ ->
        "ESSENTIALS"
    end
  end

  def essentials_survey_name(_), do: "ESSENTIALS"

  @doc """
  Returns a map of `%{parent_trait_id => display_order}` for the Essentials survey.
  """
  def essentials_trait_order(nil), do: %{}

  def essentials_trait_order(survey_id) when is_integer(survey_id) do
    order =
      survey_id
      |> Surveys.parent_traits_for_survey_ordered()
      |> Map.new(fn {id, _name, order} -> {id, order || 999_999} end)

    visible =
      Repo.all(
        from t in Trait,
          where:
            t.id in ^Map.keys(order) and is_nil(t.parent_trait_id) and t.sensitivity_score < 2,
          select: t.id
      )

    Map.take(order, visible)
  end

  @doc """
  Returns a map of `%{parent_trait_id => live_campaign_count}` across currently
  live Sponster campaigns using active `include` trait groups.
  """
  def live_campaign_demand(now \\ NaiveDateTime.utc_now()) do
    from(c in Campaign,
      as: :campaign,
      join: tb in TargetBand,
      on: tb.target_id == c.target_id,
      join: tbtg in TargetBandTraitGroup,
      on: tbtg.target_band_id == tb.id,
      join: tg in TraitGroup,
      on: tg.id == tbtg.trait_group_id,
      where:
        tg.role == "include" and
          is_nil(tg.deactivated_at) and
          not is_nil(tg.parent_trait_id),
      group_by: tg.parent_trait_id,
      select: {tg.parent_trait_id, count(c.id, :distinct)}
    )
    |> CampaignFilters.live_now(now)
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Returns prioritized unanswered surveyed traits for `me_file_id`.

  Options:
    * `:grant` - optional MeCP grant; restricts results to the grant's scope
    * `:category_id` - optional trait category id to stay within one context
    * `:exclude_trait_ids` - list of parent trait ids to exclude
    * `:exclude_trait_names` - list of trait names to exclude
    * `:limit` - max traits returned (default `6`, or `:all`)
    * `:only_high_value` - when `true`, returns only Essentials or live-campaign traits
    * `:url_style` - `:relative` (default) or `:absolute`
    * `:now` - reference `NaiveDateTime` for live campaign checks
  """
  def unanswered_priority_traits(me_file_id, opts \\ []) when is_integer(me_file_id) do
    grant = Keyword.get(opts, :grant)
    category_id = Keyword.get(opts, :category_id)
    exclude_ids = Keyword.get(opts, :exclude_trait_ids, [])
    exclude_names = Keyword.get(opts, :exclude_trait_names, [])
    limit = Keyword.get(opts, :limit, 6)
    only_high_value? = Keyword.get(opts, :only_high_value, false)
    url_style = Keyword.get(opts, :url_style, :relative)
    now = Keyword.get(opts, :now, NaiveDateTime.utc_now())

    scope =
      case grant do
        %{scope: scope_map} when is_map(scope_map) -> Scope.from_grant(scope_map)
        _ -> Scope.all()
      end

    answered_ids = answered_parent_ids(me_file_id)
    max_score = TagPolicy.proactive_max_score(me_file_id)
    excluded_ids = Enum.uniq(answered_ids ++ exclude_ids)

    survey_id = essentials_survey_id()
    survey_name = essentials_survey_name(survey_id)
    essentials_order = essentials_trait_order(survey_id)
    demand_map = live_campaign_demand(now)

    essentials_remaining_count =
      essentials_order
      |> Map.keys()
      |> Enum.count(fn id -> id not in answered_ids end)

    surveyed_parent_ids =
      from(sq in "survey_questions",
        join: sqs in "survey_question_surveys",
        on: sqs.survey_question_id == sq.id,
        join: s in "surveys",
        on: s.id == sqs.survey_id,
        where: s.active == true and not is_nil(sq.trait_id),
        select: sq.trait_id,
        distinct: true
      )

    base =
      from(t in Trait,
        where:
          is_nil(t.parent_trait_id) and
            t.sensitivity_score <= ^max_score and
            t.is_active == true and
            t.id in subquery(surveyed_parent_ids) and
            t.id not in ^excluded_ids and
            t.input_type != "single_select_zip",
        select: %{
          id: t.id,
          name: t.trait_name,
          category_id: t.trait_category_id,
          display_order: t.display_order
        }
      )

    query =
      base
      |> then(fn q ->
        if is_integer(category_id),
          do: from(t in q, where: t.trait_category_id == ^category_id),
          else: q
      end)
      |> then(fn q ->
        if exclude_names != [],
          do: from(t in q, where: t.trait_name not in ^exclude_names),
          else: q
      end)

    ranked =
      query
      |> Repo.all()
      |> Enum.filter(fn row ->
        Scope.allows?(scope, %{category_key: row.category_id, trait_id: row.id})
      end)
      |> Enum.map(fn row ->
        essential_order = Map.get(essentials_order, row.id)
        live_campaigns = Map.get(demand_map, row.id, 0)

        %{
          id: row.id,
          name: row.name,
          category_id: row.category_id,
          display_order: row.display_order || 999_999,
          essential?: not is_nil(essential_order),
          essential_order: essential_order,
          live_campaigns: live_campaigns,
          builder_url: TagIntegrity.trait_builder_url(row.id, url_style)
        }
      end)
      |> then(fn list ->
        if only_high_value?,
          do: Enum.filter(list, &(&1.essential? or &1.live_campaigns > 0)),
          else: list
      end)
      |> Enum.sort_by(&sort_key/1)

    traits =
      case limit do
        :all -> ranked
        n when is_integer(n) and n > 0 -> Enum.take(ranked, n)
        _ -> ranked
      end

    %{
      essentials_survey_id: survey_id,
      essentials_survey_name: survey_name,
      essentials_survey_url:
        if(is_integer(survey_id),
          do: TagIntegrity.survey_builder_url(survey_id, url_style),
          else: nil
        ),
      essentials_remaining_count: essentials_remaining_count,
      traits: traits
    }
  end

  @doc """
  Formats a compact prompt block for `Qai.system_prompt/2` and
  `Qai.messages_system_prompt/2`. Returns `nil` when there are no unanswered
  survey or high-demand traits.
  """
  def format_prompt_section(%{traits: traits} = data) do
    survey_name = Map.get(data, :essentials_survey_name) || "ESSENTIALS"
    essentials = Enum.filter(traits, & &1.essential?)
    high_demand = Enum.filter(traits, &(not &1.essential? and &1.live_campaigns > 0))

    lines =
      []
      |> then(fn acc ->
        cond do
          essentials != [] ->
            names = Enum.map_join(essentials, ", ", & &1.name)

            survey_note =
              if is_binary(data.essentials_survey_url),
                do: " (full #{survey_name} survey: #{data.essentials_survey_url})",
                else: ""

            acc ++
              [
                "- #{survey_name} (#{data.essentials_remaining_count} remaining): #{names}#{survey_note}"
              ]

          data.essentials_remaining_count > 0 and is_binary(data.essentials_survey_url) ->
            acc ++
              [
                "- #{survey_name} (#{data.essentials_remaining_count} remaining in-app): #{data.essentials_survey_url}"
              ]

          true ->
            acc
        end
      end)
      |> then(fn acc ->
        if high_demand != [] do
          names = Enum.map_join(high_demand, ", ", & &1.name)
          acc ++ ["- High-demand offer tags: #{names}"]
        else
          acc
        end
      end)

    case lines do
      [] ->
        nil

      list ->
        """
        HIGH-VALUE UNANSWERED TAGS (prioritize these when switching gears or when the user asks what to tag next; never mention specific advertisers or guarantee payouts):
        #{Enum.join(list, "\n")}
        """
        |> String.trim()
    end
  end

  defp answered_parent_ids(me_file_id) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: t.id == mt.trait_id,
      where: mt.me_file_id == ^me_file_id,
      select: coalesce(t.parent_trait_id, t.id),
      distinct: true
    )
    |> Repo.all()
  end

  defp sort_key(trait) do
    cond do
      trait.essential? ->
        {0, trait.essential_order, -trait.live_campaigns, trait.display_order, trait.id}

      trait.live_campaigns > 0 ->
        {1, -trait.live_campaigns, trait.display_order, trait.id, 0}

      true ->
        {2, trait.display_order, trait.id, 0, 0}
    end
  end
end
