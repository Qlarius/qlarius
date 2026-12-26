defmodule Qlarius.Qai.TagPriorities do
  @moduledoc """
  Ranks unanswered MeFile traits by value to the user:
  1. Strong Start Essentials survey traits (`STRONG_START_SURVEY_ID`)
  2. Traits actively targeted by live Sponster campaigns (via include trait groups)
  3. Other active surveyed traits ordered by catalog display order

  The candidates come from `Qlarius.YouData.TagRecommendations`, which Builder
  shares. This module keeps Qai's own order and return shape.

  Respects the active MeCP grant's `Scope` and never exposes advertiser or
  campaign identities — only which traits carry the highest matching value.
  """

  import Ecto.Query

  alias Qlarius.Qai.TagIntegrity
  alias Qlarius.Repo
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.TagRecommendations
  alias Qlarius.YouData.TagRecommendations.Rollout
  alias Qlarius.YouData.TraitApplicability

  @doc """
  Returns the configured onboarding essentials survey ID, or `nil` if unset.
  """
  defdelegate essentials_survey_id, to: TagRecommendations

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
  defdelegate essentials_trait_order(survey_id), to: TagRecommendations

  @doc """
  Returns a map of `%{parent_trait_id => live_campaign_count}` across currently
  live Sponster campaigns using active `include` trait groups.
  """
  defdelegate live_campaign_demand(now \\ NaiveDateTime.utc_now()), to: TagRecommendations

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
    limit = Keyword.get(opts, :limit, 6)
    only_high_value? = Keyword.get(opts, :only_high_value, false)
    url_style = Keyword.get(opts, :url_style, :relative)

    answered_ids = TagRecommendations.answered_parent_ids(me_file_id)
    survey_id = essentials_survey_id()
    survey_name = essentials_survey_name(survey_id)
    essentials_order = essentials_trait_order(survey_id)

    essentials_remaining_count =
      TraitApplicability.allowed_parent_ids(me_file_id, Map.keys(essentials_order),
        protected_triggers: false,
        scope: grant_scope(opts[:grant])
      )
      |> Enum.count(fn id -> id not in answered_ids end)

    ranked =
      me_file_id
      |> ordered_candidates(
        opts
        |> Keyword.take([:grant, :category_id, :exclude_trait_ids, :exclude_trait_names, :now])
        |> Keyword.merge(answered_ids: answered_ids, essentials_order: essentials_order)
      )
      |> Enum.map(fn row ->
        row
        |> Map.take([
          :id,
          :name,
          :category_id,
          :display_order,
          :essential?,
          :essential_order,
          :live_campaigns
        ])
        |> Map.put(:builder_url, TagIntegrity.trait_builder_url(row.id, url_style))
      end)
      |> then(fn list ->
        if only_high_value?,
          do: Enum.filter(list, &(&1.essential? or &1.live_campaigns > 0)),
          else: list
      end)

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

  defp grant_scope(%{scope: scope}) when is_map(scope),
    do: Qlarius.MeCP.Capsules.Scope.from_grant(scope)

  defp grant_scope(_), do: nil

  @doc """
  Formats a compact prompt block for `Qai.system_prompt/2` and
  `Qai.messages_system_prompt/2`. Returns `nil` when there are no unanswered
  survey or other suggested traits.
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
          acc ++ ["- More to tag: #{names}"]
        else
          acc
        end
      end)

    case lines do
      [] ->
        nil

      list ->
        """
        SUGGESTED NEXT TAGS (offer these when switching gears or when the user asks what to tag next; never say why one is listed, that advertisers want it, or that it brings ads or money):
        #{Enum.join(list, "\n")}
        """
        |> String.trim()
    end
  end

  # With the shared menu on, Qai offers what Builder would, in the same order.
  defp ordered_candidates(me_file_id, opts) do
    if Rollout.qai?() do
      TagRecommendations.ranked(me_file_id, opts)
    else
      me_file_id |> TagRecommendations.candidates(opts) |> Enum.sort_by(&sort_key/1)
    end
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
