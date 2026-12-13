defmodule Qlarius.Qai.TagIntegrity do
  @moduledoc """
  Inspects `Qlarius.YouData.TagQuality` warnings for Qai (both in-app chat and
  Messages), respects the active MeCP grant scope, and formats concise prompt
  context plus exact in-app deep links for complex tag maintenance.
  """

  import Ecto.Query

  alias Qlarius.Qai.TagPolicy
  alias Qlarius.MeCP.Capsules.Scope
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.TagQuality
  alias Qlarius.YouData.Traits.{Trait, TraitRelationship}

  @actionable_checks [:expired, :stale, :count, :conflict, :exclusive, :requires]

  @doc """
  Returns prioritized actionable integrity warnings for `me_file_id`.

  Options:
    * `:grant` - optional `%Qlarius.MeCP.Grants.Grant{}`; restricts results to the grant's scope
    * `:trait_id` - optional parent trait id to inspect a single trait
    * `:limit` - max warnings returned (default `6`, or `:all`)
    * `:now` - reference `DateTime` (default `DateTime.utc_now/0`)
    * `:url_style` - `:relative` (default) or `:absolute` (full public URL for SMS/Messages)
  """
  def warnings_for_me_file(me_file_id, opts \\ []) when is_integer(me_file_id) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    grant = Keyword.get(opts, :grant)
    only_trait_id = Keyword.get(opts, :trait_id)
    limit = Keyword.get(opts, :limit, 6)
    url_style = Keyword.get(opts, :url_style, :relative)

    scope =
      case grant do
        %{scope: scope_map} when is_map(scope_map) -> Scope.from_grant(scope_map)
        _ -> Scope.all()
      end

    quality = TagQuality.for_me_file(me_file_id, now)

    candidate_entries =
      quality
      |> Enum.filter(fn {parent_id, entry} ->
        is_integer(parent_id) and parent_id > 0 and
          (is_nil(only_trait_id) or parent_id == only_trait_id) and
          entry.status in [:yellow, :red]
      end)
      |> Enum.map(fn {parent_id, entry} ->
        actionable =
          Enum.filter(entry.reasons, fn reason ->
            reason.status in [:yellow, :red] and reason.check in @actionable_checks
          end)

        {parent_id, actionable}
      end)
      |> Enum.reject(fn {_parent_id, reasons} -> reasons == [] end)

    if candidate_entries == [] do
      []
    else
      parent_ids =
        Enum.flat_map(candidate_entries, fn {id, reasons} ->
          [id | for(%{tag: %{parent_id: other}} <- reasons, do: other)]
        end)

      max_score = TagPolicy.proactive_max_score(me_file_id)

      parents =
        parent_ids
        |> load_parents(max_score)
        |> Map.filter(fn {_id, parent} ->
          Scope.allows?(scope, %{category_key: parent.trait_category_id, trait_id: parent.id})
        end)

      hidden_requires = hidden_requires_sources(candidate_entries, max_score)

      scoped_entries =
        for {id, reasons} <- candidate_entries, Map.has_key?(parents, id) do
          visible =
            Enum.filter(reasons, fn
              %{check: :conflict, tag: %{parent_id: other}} -> Map.has_key?(parents, other)
              %{check: :conflict} -> false
              %{check: :requires} -> id not in hidden_requires
              _ -> true
            end)

          {id, visible}
        end

      scoped_ids = Enum.map(scoped_entries, &elem(&1, 0))
      current_values_by_parent = load_current_values(me_file_id, scoped_ids)
      survey_ids_by_parent = load_active_survey_ids(scoped_ids)

      warnings =
        scoped_entries
        |> Enum.flat_map(fn {parent_id, reasons} ->
          parent = Map.fetch!(parents, parent_id)
          values = Map.get(current_values_by_parent, parent_id, [])
          survey_id = Map.get(survey_ids_by_parent, parent_id)
          build_warnings(parent, reasons, values, survey_id, url_style)
        end)
        |> Enum.sort_by(&sort_key/1)

      case limit do
        :all -> warnings
        n when is_integer(n) and n > 0 -> Enum.take(warnings, n)
        _ -> warnings
      end
    end
  end

  @doc """
  Returns true when `parent_trait_id` currently has a `:stale` or `:expired`
  freshness warning on `me_file_id`.
  """
  def stale_or_expired?(me_file_id, parent_trait_id, now \\ DateTime.utc_now())
      when is_integer(me_file_id) and is_integer(parent_trait_id) do
    case Map.get(TagQuality.for_me_file(me_file_id, now), parent_trait_id) do
      %{reasons: reasons} ->
        Enum.any?(reasons, &(&1.check in [:stale, :expired] and &1.status in [:yellow, :red]))

      _ ->
        false
    end
  end

  @doc """
  Returns the highest-priority confirmable warning (`:count` or `:conflict`)
  currently active on `parent_trait_id`, or `nil` if none.
  """
  def post_update_warning(me_file_id, parent_trait_id, opts \\ [])
      when is_integer(me_file_id) and is_integer(parent_trait_id) do
    me_file_id
    |> warnings_for_me_file(Keyword.merge(opts, trait_id: parent_trait_id, limit: :all))
    |> Enum.find(fn w -> w.confirmable? and w.check in [:count, :conflict] end)
  end

  @doc """
  Formats a compact prompt block describing active integrity warnings and exact
  in-app deep links. Returns `nil` when there are no warnings.
  """
  def format_prompt_section(warnings, opts \\ [])

  def format_prompt_section([], _opts), do: nil

  def format_prompt_section(warnings, opts) when is_list(warnings) do
    url_style = Keyword.get(opts, :url_style, :relative)
    red_url = me_file_status_url(:red, url_style)
    yellow_url = me_file_status_url(:yellow, url_style)

    has_red? = Enum.any?(warnings, &(&1.status == :red))
    has_yellow? = Enum.any?(warnings, &(&1.status == :yellow))

    lines = Enum.map_join(warnings, "\n", &format_warning_line/1)

    overview_links =
      []
      |> then(fn acc ->
        if has_red?, do: acc ++ ["Red warnings: #{red_url}"], else: acc
      end)
      |> then(fn acc ->
        if has_yellow?, do: acc ++ ["Yellow warnings: #{yellow_url}"], else: acc
      end)
      |> Enum.join(" | ")

    """
    MEFILE INTEGRITY WARNINGS (active tag quality signals on this MeFile):
    #{lines}
    In-app filter links: #{overview_links}
    """
    |> String.trim()
  end

  def trait_builder_url(trait_id_or_name, url_style \\ :relative)

  def trait_builder_url(trait_id, :absolute) when is_integer(trait_id) do
    public_url("/go/trait/#{trait_id}")
  end

  def trait_builder_url(trait_id, _url_style) when is_integer(trait_id) do
    "/me_file_builder?trait_id=#{trait_id}"
  end

  def trait_builder_url(trait_name, url_style) when is_binary(trait_name) do
    path = "/me_file_builder?q=#{URI.encode_www_form(trait_name)}"
    format_url(path, url_style)
  end

  def survey_builder_url(survey_id, url_style \\ :relative)

  def survey_builder_url(survey_id, :absolute) when is_integer(survey_id) do
    public_url("/go/survey/#{survey_id}")
  end

  def survey_builder_url(survey_id, _url_style) when is_integer(survey_id) do
    "/me_file_builder?survey_id=#{survey_id}"
  end

  def me_file_status_url(status, url_style \\ :relative)

  def me_file_status_url(:red, :absolute), do: public_url("/go/warnings")
  def me_file_status_url(:yellow, :absolute), do: public_url("/go/review")

  def me_file_status_url(status, _url_style) when status in [:red, :yellow] do
    "/me_file?status=#{status}"
  end

  def active_survey_id_for_trait(parent_trait_id) when is_integer(parent_trait_id) do
    Map.get(load_active_survey_ids([parent_trait_id]), parent_trait_id)
  end

  def format_url(path, :absolute), do: public_url(path)
  def format_url(path, _relative), do: path

  def public_url(path) do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}#{path}"
  end

  defp build_warnings(parent, reasons, values, survey_id, url_style) do
    {conflicts, others} = Enum.split_with(reasons, &(&1.check == :conflict))

    conflict_entries =
      case conflicts do
        [] ->
          []

        list ->
          worst_status = if Enum.any?(list, &(&1.status == :red)), do: :red, else: :yellow

          rel_ids =
            list |> Enum.map(& &1[:relationship_id]) |> Enum.reject(&is_nil/1) |> Enum.uniq()

          summary = list |> Enum.map(& &1.text) |> Enum.uniq() |> Enum.join(" ")

          [
            base_warning(parent, values, survey_id, url_style)
            |> Map.merge(%{
              status: worst_status,
              check: :conflict,
              text: summary,
              confirmable?: Enum.any?(list, &(&1[:confirmable] == true)),
              relationship_ids: rel_ids
            })
          ]
      end

    other_entries =
      Enum.map(others, fn reason ->
        base_warning(parent, values, survey_id, url_style)
        |> Map.merge(%{
          status: reason.status,
          check: reason.check,
          text: reason.text,
          confirmable?: reason[:confirmable] == true,
          relationship_ids: []
        })
      end)

    conflict_entries ++ other_entries
  end

  defp base_warning(parent, values, survey_id, url_style) do
    %{
      trait_id: parent.id,
      trait_name: parent.trait_name,
      current_values: values,
      value_count: length(values),
      ideal_min_tags: parent.ideal_min_tags,
      ideal_max_tags: parent.ideal_max_tags,
      hard_max_tags: parent.hard_max_tags,
      count_limit: parent.ideal_max_tags || parent.hard_max_tags,
      survey_id: survey_id,
      builder_url: trait_builder_url(parent.id, url_style),
      survey_url: if(survey_id, do: survey_builder_url(survey_id, url_style), else: nil)
    }
  end

  defp format_warning_line(w) do
    severity = String.upcase(to_string(w.status))
    values_str = Enum.join(w.current_values, ", ")

    detail =
      case w.check do
        :expired ->
          "Out of date (current: #{values_str}). Offer to refresh & confirm current values or update if changed."

        :stale ->
          "Due for a review (current: #{values_str}). Offer to refresh & confirm current values or update if changed."

        :count when w.confirmable? ->
          limit_note =
            if is_integer(w.count_limit), do: "ideal <= #{w.count_limit}", else: "high tag count"

          "#{w.value_count} tags (#{limit_note}; current: #{values_str}). Too many tags — suggest prioritizing/trimming or confirming all are accurate & equal priority."

        :count ->
          "#{w.value_count} tag(s) (current: #{values_str}): #{w.text}"

        :conflict ->
          rel_note =
            if w.relationship_ids != [],
              do: " [relationship_ids: #{Enum.join(w.relationship_ids, ",")}]",
              else: ""

          "#{w.text}#{rel_note} — ask if one changed or offer to confirm both are accurate."

        _ ->
          "#{w.text} (current: #{values_str})"
      end

    "- [#{severity} #{w.check}] #{w.trait_name}: #{detail} (edit in app: #{w.builder_url})"
  end

  defp sort_key(w) do
    status_rank = if w.status == :red, do: 0, else: 1

    check_rank =
      case w.check do
        :expired -> 0
        :count -> if w.confirmable?, do: 1, else: 6
        :conflict -> 2
        :stale -> 3
        :exclusive -> 4
        :requires -> 5
        _ -> 7
      end

    {status_rank, check_rank, String.downcase(w.trait_name)}
  end

  defp load_parents(parent_ids, max_score) do
    Repo.all(
      from t in Trait,
        where:
          t.id in ^parent_ids and is_nil(t.parent_trait_id) and t.sensitivity_score <= ^max_score,
        select: %{
          id: t.id,
          trait_name: t.trait_name,
          trait_category_id: t.trait_category_id,
          ideal_min_tags: t.ideal_min_tags,
          ideal_max_tags: t.ideal_max_tags,
          hard_max_tags: t.hard_max_tags
        }
    )
    |> Map.new(&{&1.id, &1})
  end

  # A requires reason is free text with no target id. Suppress the source's
  # requires notes if any target could name a Builder-only topic or value.
  defp hidden_requires_sources(entries, max_score) do
    ids = for {id, reasons} <- entries, Enum.any?(reasons, &(&1.check == :requires)), do: id

    if ids == [] do
      []
    else
      Repo.all(
        from r in TraitRelationship,
          join: t in Trait,
          on: t.id == r.trait_id,
          join: other in Trait,
          on: other.id == r.related_trait_id,
          join: parent in Trait,
          on: parent.id == coalesce(other.parent_trait_id, other.id),
          where:
            r.kind == "requires" and coalesce(t.parent_trait_id, t.id) in ^ids and
              parent.sensitivity_score > ^max_score,
          select: coalesce(t.parent_trait_id, t.id)
      )
    end
  end

  defp load_current_values(_me_file_id, []), do: %{}

  defp load_current_values(me_file_id, parent_ids) do
    Repo.all(
      from mt in MeFileTag,
        join: t in Trait,
        on: t.id == mt.trait_id,
        where:
          mt.me_file_id == ^me_file_id and
            t.is_skipped_tag == false and
            coalesce(t.parent_trait_id, t.id) in ^parent_ids,
        order_by: [asc: t.display_order, asc: t.trait_name],
        select: {coalesce(t.parent_trait_id, t.id), t.trait_name}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp load_active_survey_ids([]), do: %{}

  defp load_active_survey_ids(parent_ids) do
    Repo.all(
      from sq in "survey_questions",
        join: sqs in "survey_question_surveys",
        on: sqs.survey_question_id == sq.id,
        join: s in "surveys",
        on: s.id == sqs.survey_id,
        where: s.active == true and sq.trait_id in ^parent_ids,
        group_by: sq.trait_id,
        select: {sq.trait_id, min(s.id)}
    )
    |> Map.new()
  end
end
