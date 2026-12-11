defmodule Qlarius.Sponster.Campaigns.AgeGate do
  @moduledoc """
  Enforces minimum-age targeting for campaigns whose media piece belongs to an
  age-gated `AdCategory` (18+ or 21+).

  Every band of the target — including outer rings — must carry at least one
  include `TraitGroup` whose traits are all numeric Age (parent 93) traits at
  or above the category's `age_min`, and no include group on the band may hold
  underage or non-numeric Age traits. Anti-Trait Groups alone do not satisfy
  compliance because they cannot exclude MeFiles without an age tag.
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.Sponster.Ads.{AdCategory, MediaPiece}

  alias Qlarius.Sponster.Campaigns.{
    Campaign,
    MediaRun,
    MediaSequence,
    Target,
    TargetBand,
    TargetBandTraitGroup,
    Targets,
    TraitGroup
  }

  alias Qlarius.YouData.Traits.Trait

  @age_parent_trait_id 93

  @legacy_risk_keywords ~w(
    alcohol alcoholic beer wine liquor spirit brewery breweries distillery distilleries
    bar nightclub tavern pub
    tobacco cigarette cigar vape vaping nicotine smoking
    cannabis marijuana hemp cbd dispensary dispensaries
    gambling casino betting sportsbook poker lottery bingo sweepstake fantasy
    firearm gun ammo ammunition weapon knife knives taser
    adult erotic novelty novelties sexual
    tattoo tanning dating crypto nft
  )

  def age_parent_trait_id, do: @age_parent_trait_id

  @doc """
  Checks whether a campaign's target bands satisfy the age-gate rules of every
  media piece in its sequence.
  """
  def check_campaign(%Campaign{target_id: target_id, media_sequence_id: seq_id}) do
    check_target_and_sequence(target_id, seq_id)
  end

  def check_campaign(campaign_id) when is_integer(campaign_id) do
    case Repo.get(Campaign, campaign_id) do
      nil -> {:error, :not_found}
      campaign -> check_campaign(campaign)
    end
  end

  @doc """
  Checks whether `target` satisfies the age-gate rules of every media piece in
  `media_sequence`.
  """
  def check_target_and_sequence(target_or_id, sequence_or_id) do
    target_id = extract_id(target_or_id)
    sequence_id = extract_id(sequence_or_id)

    categories = categories_for_sequence(sequence_id)

    if Enum.any?(categories, &(&1.age_gated == true)) do
      bands = Targets.get_bands_for_target(target_id)
      check_bands_for_categories(bands, categories)
    else
      :ok
    end
  end

  @doc """
  Checks all non-deactivated campaigns using `target_id`. Pass `proposed_bands`
  (a list of band maps/structs with `:trait_groups` preloaded including
  `:traits`) to validate an edit before writing it.
  """
  def check_campaigns_using_target(target_id, proposed_bands \\ nil) when is_integer(target_id) do
    campaigns =
      from(c in Campaign,
        where: c.target_id == ^target_id and is_nil(c.deactivated_at),
        preload: [media_sequence: [media_runs: [media_piece: :ad_category]]]
      )
      |> Repo.all()

    gated_categories =
      campaigns
      |> Enum.flat_map(&campaign_categories/1)
      |> Enum.filter(&(&1.age_gated == true))
      |> Enum.uniq_by(& &1.id)

    if gated_categories == [] do
      :ok
    else
      bands = proposed_bands || Targets.get_bands_for_target(target_id)
      check_bands_for_categories(bands, gated_categories)
    end
  end

  @doc """
  Checks all non-deactivated campaigns using `media_piece_id` against the
  proposed `new_ad_category_id`.
  """
  def check_campaigns_using_media_piece(media_piece_id, new_ad_category_id)
      when is_integer(media_piece_id) do
    category =
      if is_integer(new_ad_category_id), do: Repo.get(AdCategory, new_ad_category_id), else: nil

    if category && category.age_gated == true do
      target_ids =
        from(c in Campaign,
          join: r in MediaRun,
          on: r.media_sequence_id == c.media_sequence_id,
          where: r.media_piece_id == ^media_piece_id and is_nil(c.deactivated_at),
          select: c.target_id,
          distinct: true
        )
        |> Repo.all()

      Enum.reduce_while(target_ids, :ok, fn target_id, :ok ->
        bands = Targets.get_bands_for_target(target_id)

        case check_bands_for_category(bands, category) do
          :ok -> {:cont, :ok}
          {:error, _} = err -> {:halt, err}
        end
      end)
    else
      :ok
    end
  end

  @doc """
  Checks all non-deactivated campaigns whose target references `trait_group_id`,
  simulating that group holding `proposed_trait_ids`.
  """
  def check_campaigns_using_trait_group(trait_group_id, proposed_trait_ids)
      when is_integer(trait_group_id) and is_list(proposed_trait_ids) do
    target_ids =
      from(tbtg in TargetBandTraitGroup,
        join: tb in TargetBand,
        on: tb.id == tbtg.target_band_id,
        join: c in Campaign,
        on: c.target_id == tb.target_id,
        where: tbtg.trait_group_id == ^trait_group_id and is_nil(c.deactivated_at),
        select: tb.target_id,
        distinct: true
      )
      |> Repo.all()

    if target_ids == [] do
      :ok
    else
      proposed_traits =
        from(t in Trait, where: t.id in ^proposed_trait_ids)
        |> Repo.all()

      Enum.reduce_while(target_ids, :ok, fn target_id, :ok ->
        proposed_bands =
          target_id
          |> Targets.get_bands_for_target()
          |> Enum.map(fn band ->
            updated_groups =
              Enum.map(band.trait_groups, fn tg ->
                if tg.id == trait_group_id, do: %{tg | traits: proposed_traits}, else: tg
              end)

            %{band | trait_groups: updated_groups}
          end)

        case check_campaigns_using_target(target_id, proposed_bands) do
          :ok -> {:cont, :ok}
          {:error, _} = err -> {:halt, err}
        end
      end)
    end
  end

  @doc """
  Pure check of a target's bands against a single `AdCategory`.
  """
  def check_bands_for_category(_bands, nil), do: :ok
  def check_bands_for_category(_bands, %AdCategory{age_gated: false}), do: :ok
  def check_bands_for_category(_bands, %AdCategory{age_gated: nil}), do: :ok

  def check_bands_for_category(_bands, %AdCategory{age_gated: true, age_min: age_min} = category)
      when not (is_integer(age_min) and age_min > 0) do
    {:error,
     {:age_gate_violation,
      %{
        category_label: category_label(category),
        row_id: category.row_id,
        age_min: nil,
        reason: :missing_age_min,
        offending_bands: []
      }}}
  end

  def check_bands_for_category(bands, %AdCategory{age_gated: true, age_min: age_min} = category)
      when is_list(bands) do
    sorted = sort_bands(bands)

    offending =
      sorted
      |> Enum.with_index()
      |> Enum.reduce([], fn {band, idx}, acc ->
        case evaluate_band(band, age_min) do
          :ok ->
            acc

          {:error, issue, underage_ages} ->
            label = if idx == 0, do: "Bullseye", else: "Ring #{idx}"

            [
              %{
                band_id: Map.get(band, :id),
                band_label: label,
                issue: issue,
                underage_ages: underage_ages
              }
              | acc
            ]
        end
      end)
      |> Enum.reverse()

    cond do
      sorted == [] ->
        {:error,
         {:age_gate_violation,
          %{
            category_label: category_label(category),
            row_id: category.row_id,
            age_min: age_min,
            reason: :no_bands,
            offending_bands: []
          }}}

      offending == [] ->
        :ok

      true ->
        {:error,
         {:age_gate_violation,
          %{
            category_label: category_label(category),
            row_id: category.row_id,
            age_min: age_min,
            reason: :non_compliant_bands,
            offending_bands: offending
          }}}
    end
  end

  @doc """
  Plain-English error message naming the category, minimum age, offending
  bands, and how to fix it.
  """
  def format_error(%{reason: :missing_age_min} = details) do
    "Ad category #{category_display(details)} is marked age-gated but has no minimum age configured. " <>
      "Set a valid minimum age (18 or 21) on the ad category before saving or launching."
  end

  def format_error(%{reason: :no_bands, age_min: age_min} = details) do
    "Ad category #{category_display(details)} requires ages #{age_min}+, but the target has no bands. " <>
      "Add at least one band with an include Age (parent #{@age_parent_trait_id}) trait group containing only ages #{age_min} and older."
  end

  def format_error(%{age_min: age_min, offending_bands: offending} = details) do
    band_summary =
      offending
      |> Enum.map_join("; ", fn
        %{band_label: label, issue: :underage_traits, underage_ages: [_ | _] = ages} ->
          "#{label} includes age(s) under #{age_min} (#{Enum.join(ages, ", ")})"

        %{band_label: label, issue: :underage_traits} ->
          "#{label} includes invalid or underage Age traits"

        %{band_label: label, issue: :missing_age_group} ->
          "#{label} has no compliant include Age (#{age_min}+) trait group"
      end)

    "Ad category #{category_display(details)} requires ages #{age_min}+ on every target band. " <>
      "Failed: #{band_summary}. " <>
      "Add an include Age (parent #{@age_parent_trait_id}) trait group with only ages #{age_min} and older to every band (outer rings included); exclusions alone do not count."
  end

  @doc """
  Read-only audit of all launched, non-deactivated campaigns whose current
  media piece and target bands violate the age-gate rule.
  """
  def audit_launched_campaigns do
    from(c in Campaign,
      where: not is_nil(c.launched_at) and is_nil(c.deactivated_at),
      order_by: [asc: c.id],
      preload: [
        :marketer,
        target: [target_bands: [trait_groups: :traits]],
        media_sequence: [media_runs: [media_piece: :ad_category]]
      ]
    )
    |> Repo.all()
    |> Enum.reduce([], fn campaign, acc ->
      categories = campaign_categories(campaign)
      bands = (campaign.target && campaign.target.target_bands) || []

      case check_bands_for_categories(bands, categories) do
        :ok ->
          acc

        {:error, {:age_gate_violation, details}} ->
          [%{campaign: campaign, details: details, message: format_error(details)} | acc]
      end
    end)
    |> Enum.reverse()
  end

  @doc """
  Read-only audit of legacy (ungated) ad category rows whose label or name
  suggests an age-restricted vertical, along with media piece and launched
  campaign counts.
  """
  def audit_legacy_ad_categories do
    legacy_rows =
      from(c in AdCategory,
        where:
          (like(c.row_id, "LEGACY-%") or c.cohort == "legacy") and
            (c.age_gated == false or is_nil(c.age_gated)),
        order_by: [asc: c.row_id]
      )
      |> Repo.all()

    flagged =
      Enum.filter(legacy_rows, fn row ->
        haystack =
          [row.ad_label, row.category_name, row.category_label, row.meta_1, row.meta_2, row.meta_3]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(" ")
          |> String.downcase()

        Enum.any?(@legacy_risk_keywords, fn kw ->
          Regex.match?(~r/\b#{Regex.escape(kw)}(?:s|es)?\b/, haystack)
        end)
      end)

    piece_counts =
      from(p in MediaPiece,
        where: p.ad_category_id in ^Enum.map(flagged, & &1.id),
        group_by: p.ad_category_id,
        select: {p.ad_category_id, count(p.id)}
      )
      |> Repo.all()
      |> Map.new()

    launched_counts =
      from(c in Campaign,
        join: r in MediaRun,
        on: r.media_sequence_id == c.media_sequence_id,
        join: p in MediaPiece,
        on: p.id == r.media_piece_id,
        where:
          p.ad_category_id in ^Enum.map(flagged, & &1.id) and not is_nil(c.launched_at) and
            is_nil(c.deactivated_at),
        group_by: p.ad_category_id,
        select: {p.ad_category_id, count(c.id, :distinct)}
      )
      |> Repo.all()
      |> Map.new()

    Enum.map(flagged, fn row ->
      %{
        category: row,
        media_pieces_count: Map.get(piece_counts, row.id, 0),
        launched_campaigns_count: Map.get(launched_counts, row.id, 0)
      }
    end)
  end

  # --- internals ---

  defp check_bands_for_categories(bands, categories) do
    Enum.reduce_while(categories, :ok, fn category, :ok ->
      case check_bands_for_category(bands, category) do
        :ok -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp evaluate_band(band, age_min) do
    include_groups =
      band
      |> Map.get(:trait_groups, [])
      |> Enum.reject(&TraitGroup.anti?/1)
      |> ensure_traits_loaded()

    underage = underage_ages_in_include_groups(include_groups, age_min)
    has_invalid_age_trait = has_non_numeric_age_trait?(include_groups)
    has_compliant_age_group = Enum.any?(include_groups, &compliant_age_group?(&1, age_min))

    cond do
      underage != [] or has_invalid_age_trait ->
        {:error, :underage_traits, underage}

      has_compliant_age_group ->
        :ok

      true ->
        {:error, :missing_age_group, []}
    end
  end

  defp compliant_age_group?(%{traits: traits}, age_min) when is_list(traits) and traits != [] do
    Enum.all?(traits, fn trait ->
      trait.parent_trait_id == @age_parent_trait_id and
        case parse_age(trait.trait_name) do
          {:ok, age} -> age >= age_min
          :error -> false
        end
    end)
  end

  defp compliant_age_group?(_, _), do: false

  defp underage_ages_in_include_groups(include_groups, age_min) do
    include_groups
    |> Enum.flat_map(&(&1.traits || []))
    |> Enum.filter(&(&1.parent_trait_id == @age_parent_trait_id))
    |> Enum.reduce([], fn trait, acc ->
      case parse_age(trait.trait_name) do
        {:ok, age} when age < age_min -> [age | acc]
        _ -> acc
      end
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp has_non_numeric_age_trait?(include_groups) do
    include_groups
    |> Enum.flat_map(&(&1.traits || []))
    |> Enum.filter(&(&1.parent_trait_id == @age_parent_trait_id))
    |> Enum.any?(fn trait -> parse_age(trait.trait_name) == :error end)
  end

  defp parse_age(name) when is_binary(name) do
    case Integer.parse(String.trim(name)) do
      {age, ""} when age >= 0 -> {:ok, age}
      _ -> :error
    end
  end

  defp parse_age(_), do: :error

  defp ensure_traits_loaded(groups) do
    needs_load? = Enum.any?(groups, fn g -> not is_list(Map.get(g, :traits)) end)
    if needs_load?, do: Repo.preload(groups, :traits), else: groups
  end

  defp sort_bands(bands) do
    Enum.sort_by(bands, &Targets.restrictiveness/1, :desc)
  end

  defp categories_for_sequence(sequence_id) when is_integer(sequence_id) do
    from(c in AdCategory,
      join: p in MediaPiece,
      on: p.ad_category_id == c.id,
      join: r in MediaRun,
      on: r.media_piece_id == p.id,
      where: r.media_sequence_id == ^sequence_id,
      distinct: true
    )
    |> Repo.all()
  end

  defp categories_for_sequence(_), do: []

  defp campaign_categories(%Campaign{media_sequence: %MediaSequence{media_runs: runs}})
       when is_list(runs) do
    runs
    |> Enum.map(&(&1.media_piece && &1.media_piece.ad_category))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
  end

  defp campaign_categories(_), do: []

  defp extract_id(%Target{id: id}), do: id
  defp extract_id(%MediaSequence{id: id}), do: id
  defp extract_id(id) when is_integer(id), do: id

  defp extract_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp extract_id(_), do: nil

  defp category_label(%AdCategory{ad_label: label}) when is_binary(label) and label != "",
    do: label

  defp category_label(%AdCategory{category_name: name}) when is_binary(name) and name != "",
    do: name

  defp category_label(%AdCategory{row_id: row_id}), do: row_id

  defp category_display(%{category_label: label, row_id: row_id})
       when is_binary(row_id) and row_id != "" do
    "\"#{label}\" (#{row_id})"
  end

  defp category_display(%{category_label: label}), do: "\"#{label}\""
end
