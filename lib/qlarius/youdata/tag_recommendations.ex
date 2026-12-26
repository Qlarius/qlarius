defmodule Qlarius.YouData.TagRecommendations do
  @moduledoc """
  Which unanswered tags to suggest to a MeFile, shared by Builder, Qai, Home
  and Ads.

  `candidates/2` returns server-side rows with targeting signals on them.
  Anything that reaches a person or a model goes through `suggestions/2`, which
  carries only prompt text, category, a safe reason and a link.
  """

  import Ecto.Query

  alias Qlarius.MeCP.Capsules.Scope
  alias Qlarius.Qai.TagIntegrity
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

  alias Qlarius.YouData.TagRecommendations.{
    History,
    Opportunity,
    Pause,
    Rollout,
    SecondChance,
    Trust
  }

  alias Qlarius.YouData.Traits
  alias Qlarius.YouData.TraitApplicability
  alias Qlarius.YouData.Traits.{Trait, TraitCategory, TraitRelationship}

  @weights %{
    near_match: 35,
    essentials: 20,
    demand: 15,
    relevance: 10,
    ease: 10,
    creator: 5,
    freshness: 5
  }

  @select_types ~w(single_select multi_select)
  @sparse_answer_count 10
  @sparse_essentials_bonus 15
  @repeat_penalty 4
  @repeat_penalty_cap 16
  @unordered 999_999
  @everyday_between_sensitive 3
  @top_matches 5

  def weights, do: @weights

  def essentials_survey_id do
    System.get_global_variable_int("STRONG_START_SURVEY_ID", nil)
  end

  @doc "Survey order of the Essentials parents, Everyday ones only: nobody is hurried into the rest."
  def essentials_trait_order(nil), do: %{}

  def essentials_trait_order(survey_id) when is_integer(survey_id) do
    order =
      survey_id
      |> Surveys.parent_traits_for_survey_ordered()
      |> Map.new(fn {id, _name, order} -> {id, order || @unordered} end)

    visible =
      Repo.all(
        from t in Trait,
          where:
            t.id in ^Map.keys(order) and is_nil(t.parent_trait_id) and t.sensitivity_score == 0,
          select: t.id
      )

    Map.take(order, visible)
  end

  @doc "Live campaigns that include each parent trait. Never leaves the server."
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

  @doc "Parents with any tag on file. A saved Skip counts as answered."
  def answered_parent_ids(me_file_id) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: t.id == mt.trait_id,
      where: mt.me_file_id == ^me_file_id,
      select: coalesce(t.parent_trait_id, t.id),
      distinct: true
    )
    |> Repo.all()
  end

  @doc """
  Unanswered parents this MeFile may be asked about, unranked.

  Options: `:grant`, `:category_id`, `:exclude_trait_ids`,
  `:exclude_trait_names`, `:now` (NaiveDateTime), and `:answered_ids`,
  `:essentials_order`, `:demand` to reuse values the caller already loaded.

  `:sensitivity` is the highest level to include. It defaults to what `Trust`
  allows in chat; Builder passes its own.

  `:second_chances` adds skipped Everyday tags that `SecondChance` says have
  rested. `ranked/2` keeps only those worth asking about again. Only Builder asks
  for them: elsewhere a suggestion stands alone, and one of these never leads.
  """
  def candidates(me_file_id, opts \\ []) when is_integer(me_file_id) do
    now = Keyword.get(opts, :now) || NaiveDateTime.utc_now()
    now_utc = DateTime.from_naive!(now, "Etc/UTC")
    scope = scope(opts[:grant])
    max_score = Keyword.get_lazy(opts, :sensitivity, fn -> Trust.chat_level(me_file_id) end)
    answered_ids = opts[:answered_ids] || answered_parent_ids(me_file_id)
    essentials = opts[:essentials_order] || essentials_trait_order(essentials_survey_id())
    demand = opts[:demand] || live_campaign_demand(now)
    history = History.by_trait(me_file_id)

    returning =
      if opts[:second_chances],
        do: SecondChance.reasons(me_file_id, history, now_utc),
        else: %{}

    excluded_ids =
      (answered_ids -- Map.keys(returning)) ++ Keyword.get(opts, :exclude_trait_ids, [])

    rows =
      max_score
      |> eligible_query(excluded_ids)
      |> where(
        ^TraitApplicability.predicate(me_file_id,
          protected_triggers: opts[:private_builder] == true and is_nil(opts[:grant]),
          scope: if(opts[:grant], do: scope)
        )
      )
      |> within_category(opts[:category_id])
      |> without_names(Keyword.get(opts, :exclude_trait_names, []))
      |> Repo.all()
      |> Enum.filter(&Scope.allows?(scope, %{category_key: &1.category_id, trait_id: &1.id}))
      |> Enum.reject(&History.suppressed?(history[&1.id], now_utc))

    options = option_counts(Enum.map(rows, & &1.id))
    related = related_parent_ids(me_file_id, scope, min(max_score, 1))

    for row <- rows, answerable?(row, options) do
      Map.merge(row, %{
        display_order: row.display_order || @unordered,
        option_count: Map.get(options, row.id, 0),
        essential?: Map.has_key?(essentials, row.id),
        essential_order: Map.get(essentials, row.id),
        live_campaigns: Map.get(demand, row.id, 0),
        related?: MapSet.member?(related, row.id),
        history: history[row.id],
        second_chance: returning[row.id]
      })
    end
  end

  @doc """
  Suggestions in the order to offer them, safe to show.

  Takes the `candidates/2` options plus `:limit`, `:url_style`, and
  `:opportunity`, the per-parent map that otherwise comes from
  `TagRecommendations.Opportunity`.
  """
  def suggestions(me_file_id, opts \\ []) do
    me_file_id
    |> ranked(opts)
    |> arrange()
    |> take(Keyword.get(opts, :limit, 24))
    |> with_questions()
    |> with_skips()
    |> Enum.map(&present(&1, Keyword.get(opts, :url_style, :relative)))
  end

  @doc """
  The one suggestion Home or an empty Ads page may show, or nil. Counts as a
  showing, and stays quiet while tagging is paused for the day. Everyday tags
  only: these pages are opened for other reasons, often with someone beside you.
  """
  def contextual(me_file_id, channel) when channel in ~w(home ads) do
    if Rollout.contextual?() and not Pause.active?(me_file_id) do
      suggestion = me_file_id |> suggestions(limit: 1, sensitivity: 0) |> List.first()
      if suggestion, do: History.record_shown(me_file_id, [suggestion.id], channel)
      suggestion
    end
  end

  @doc "Scored candidates, best first. Server-side only."
  def ranked(me_file_id, opts \\ []) do
    answered_ids = opts[:answered_ids] || answered_parent_ids(me_file_id)

    rows =
      me_file_id
      |> candidates(Keyword.put(opts, :answered_ids, answered_ids))
      |> Enum.filter(& &1.builder_enabled)

    answered_count = length(answered_ids)

    opportunity =
      Keyword.get_lazy(opts, :opportunity, fn ->
        Opportunity.load(me_file_id, Enum.map(rows, & &1.id), fn scores ->
          rows
          |> worth_asking(scores)
          |> rank(scores, answered_count)
          |> arrange()
          |> Enum.map(& &1.id)
        end)
      end)

    rows |> worth_asking(opportunity) |> rank(opportunity, answered_count)
  end

  # A skipped tag comes back only as one of the Essentials or as one of this
  # MeFile's best matches. Without scores, that leaves Essentials.
  defp worth_asking(rows, opportunity) do
    best = top_matches(rows, opportunity)
    Enum.filter(rows, &(is_nil(&1.second_chance) or &1.essential? or &1.id in best))
  end

  defp top_matches(rows, opportunity) do
    rows
    |> Enum.map(&{&1.id, get_in(opportunity, [&1.id, :near_match]) || 0.0})
    |> Enum.filter(fn {_id, near_match} -> near_match > 0 end)
    |> Enum.sort_by(fn {id, near_match} -> {-near_match, id} end)
    |> Enum.take(@top_matches)
    |> Enum.map(&elem(&1, 0))
  end

  @doc "Orders candidate rows by score. Pure, so shadow runs can call it twice."
  def rank(rows, opportunity, answered_count) do
    context = %{
      max_demand: rows |> Enum.map(& &1.live_campaigns) |> Enum.max(fn -> 0 end),
      essential_rank: essential_rank(rows),
      sparse?: answered_count < @sparse_answer_count
    }

    rows
    |> Enum.map(&Map.put(&1, :score, score(&1, Map.get(opportunity, &1.id, %{}), context)))
    |> Enum.sort_by(&{sensitive?(&1), -&1.score, &1.display_order, &1.id})
  end

  def sensitive?(suggestion), do: Map.get(suggestion, :sensitivity, 0) > 0

  @doc "Skipped before, and offered once more."
  def returning?(suggestion), do: Map.get(suggestion, :returning?, false)

  @doc "A set of cards, dealt one place at a time by `next_card/3`."
  def pick_cards(suggestions, count \\ 3) do
    1..count
    |> Enum.reduce([], fn place, cards ->
      List.wrap(next_card(suggestions, cards, place == 1)) ++ cards
    end)
    |> Enum.reverse()
  end

  @doc """
  The first suggestion that suits an empty place beside the cards in `hand`, or
  nil. A new category comes first; a repeat only fills a place that would stay
  empty. At most one card is sensitive and at most one is returning; one that
  can't go here waits for a later place. A sensitive card opens a set only when
  nothing else is left, and a returning one never does.
  """
  def next_card(suggestions, hand, opening?) do
    held = MapSet.new(hand, & &1.id)
    leading? = opening? or hand == []

    allowed =
      Enum.reject(suggestions, fn suggestion ->
        suggestion.id in held or
          Enum.any?([&sensitive?/1, &returning?/1], fn kind? ->
            kind?.(suggestion) and (leading? or Enum.any?(hand, kind?))
          end)
      end)

    Enum.find(allowed, fn suggestion ->
      not Enum.any?(hand, &(&1.category_id == suggestion.category_id))
    end) || List.first(allowed) ||
      if(hand == [], do: Enum.find(suggestions, &(not returning?(&1))))
  end

  # One sensitive tag after every three Everyday ones, so they turn up now and
  # then and never as a run.
  defp arrange(rows) do
    {sensitive, everyday} = Enum.split_with(rows, &sensitive?/1)
    everyday |> diversify() |> mix_in(by_level(sensitive))
  end

  # Levels take turns, the milder one first.
  defp by_level(rows) do
    rows
    |> Enum.group_by(& &1.sensitivity)
    |> Enum.flat_map(fn {_level, group} -> group |> diversify() |> Enum.with_index() end)
    |> Enum.sort_by(fn {row, round} -> {round, row.sensitivity} end)
    |> Enum.map(&elem(&1, 0))
  end

  defp mix_in([], sensitive), do: sensitive
  defp mix_in(everyday, []), do: everyday

  defp mix_in(everyday, [next | rest]) do
    {some, more} = Enum.split(everyday, @everyday_between_sensitive)
    some ++ [next | mix_in(more, rest)]
  end

  # The best of every category, then the second best of every category, so a
  # run of one subject never fills the page.
  defp diversify(rows) do
    rows
    |> Enum.group_by(& &1.category_id)
    |> Enum.flat_map(fn {_category, group} -> Enum.with_index(group) end)
    |> Enum.sort_by(fn {row, round} -> {round, -row.score, row.display_order, row.id} end)
    |> Enum.map(&elem(&1, 0))
  end

  defp score(row, opportunity, context) do
    features = %{
      near_match: Map.get(opportunity, :near_match, 0.0),
      creator: Map.get(opportunity, :creator, 0.0),
      essentials: essentials_feature(row, context),
      demand: demand_feature(row.live_campaigns, context.max_demand),
      relevance: if(row.related?, do: 1.0, else: 0.0),
      ease: ease(row),
      freshness: freshness(row.history)
    }

    weighted =
      Enum.reduce(@weights, 0.0, fn {key, weight}, sum -> sum + weight * features[key] end)

    weighted + sparse_bonus(row, context) - repeat_penalty(row.history)
  end

  defp essential_rank(rows) do
    rows
    |> Enum.filter(& &1.essential?)
    |> Enum.sort_by(&{&1.essential_order, &1.id})
    |> Enum.with_index()
    |> Map.new(fn {row, index} -> {row.id, index} end)
  end

  defp essentials_feature(%{essential?: false}, _context), do: 0.0

  defp essentials_feature(row, context),
    do: max(1.0 - 0.02 * context.essential_rank[row.id], 0.6)

  # Log scale: ten campaigns are not ten times as interesting as one.
  defp demand_feature(count, max) when count > 0 and max > 0,
    do: :math.log(1 + count) / :math.log(1 + max)

  defp demand_feature(_count, _max), do: 0.0

  defp ease(%{input_type: "single_select", option_count: count}) when count <= 6, do: 1.0
  defp ease(%{input_type: "single_select", option_count: count}) when count <= 15, do: 0.7
  defp ease(%{input_type: "multi_select", option_count: count}) when count <= 15, do: 0.7
  defp ease(%{input_type: type}) when type in @select_types, do: 0.4
  defp ease(_row), do: 0.3

  defp freshness(nil), do: 1.0
  defp freshness(%{shown_count: count}), do: 1 / (1 + count)

  defp sparse_bonus(%{essential?: true} = row, %{sparse?: true}),
    do: @sparse_essentials_bonus * ease(row)

  defp sparse_bonus(_row, _context), do: 0.0

  defp repeat_penalty(nil), do: 0.0

  defp repeat_penalty(%{shown_count: count}),
    do: min(count * @repeat_penalty, @repeat_penalty_cap)

  defp eligible_query(max_score, excluded_ids) do
    surveyed_ids =
      from(sq in "survey_questions",
        join: sqs in "survey_question_surveys",
        on: sqs.survey_question_id == sq.id,
        join: s in "surveys",
        on: s.id == sqs.survey_id,
        where: s.active == true and not is_nil(sq.trait_id),
        select: sq.trait_id,
        distinct: true
      )

    from(t in Trait,
      as: :applicable_parent,
      left_join: c in TraitCategory,
      on: c.id == t.trait_category_id,
      where:
        is_nil(t.parent_trait_id) and
          t.sensitivity_score <= ^max_score and
          t.is_active == true and
          t.id in subquery(surveyed_ids) and
          t.id not in ^excluded_ids and
          t.input_type != "single_select_zip",
      select: %{
        id: t.id,
        name: t.trait_name,
        category_id: t.trait_category_id,
        category_name: c.name,
        display_order: t.display_order,
        input_type: t.input_type,
        sensitivity: t.sensitivity_score,
        builder_headline: t.builder_headline,
        builder_enabled: t.builder_enabled
      }
    )
  end

  defp within_category(query, id) when is_integer(id),
    do: from(t in query, where: t.trait_category_id == ^id)

  defp within_category(query, _id), do: query

  defp without_names(query, []), do: query
  defp without_names(query, names), do: from(t in query, where: t.trait_name not in ^names)

  defp scope(%{scope: scope}) when is_map(scope), do: Scope.from_grant(scope)
  defp scope(_grant), do: Scope.all()

  defp option_counts(parent_ids) do
    from(t in Trait,
      where: t.parent_trait_id in ^parent_ids and t.is_active == true,
      where: t.is_skipped_tag == false,
      group_by: t.parent_trait_id,
      select: {t.parent_trait_id, count(t.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp answerable?(%{input_type: type, id: id}, options) when type in @select_types,
    do: Map.get(options, id, 0) > 0

  defp answerable?(_row, _options), do: true

  # A tag on file whose `requires` target is missing makes the target's parent
  # worth asking about. The edge is never reversed, `conflicts` is not a link,
  # and `excludes` is advice for marketers, so neither counts here.
  defp related_parent_ids(me_file_id, scope, max_score) do
    held =
      from(mt in MeFileTag,
        join: t in Trait,
        on: t.id == mt.trait_id,
        join: p in Trait,
        on: p.id == coalesce(t.parent_trait_id, t.id),
        where: mt.me_file_id == ^me_file_id and t.is_skipped_tag == false,
        select: %{
          trait_id: t.id,
          parent_id: p.id,
          category_id: p.trait_category_id,
          sensitivity: p.sensitivity_score
        }
      )
      |> Repo.all()

    present = Enum.flat_map(held, &[&1.trait_id, &1.parent_id]) |> Enum.uniq()

    sources =
      held
      |> Enum.filter(fn row ->
        row.sensitivity <= max_score and
          Scope.allows?(scope, %{category_key: row.category_id, trait_id: row.parent_id})
      end)
      |> Enum.flat_map(&[&1.trait_id, &1.parent_id])
      |> Enum.uniq()

    from(r in TraitRelationship,
      join: t in Trait,
      on: t.id == r.related_trait_id,
      join: p in Trait,
      on: p.id == coalesce(t.parent_trait_id, t.id),
      where: r.kind == "requires" and r.trait_id in ^sources,
      where: r.related_trait_id not in ^present,
      where: p.sensitivity_score <= ^max_score,
      select: %{id: p.id, category_id: p.trait_category_id},
      distinct: true
    )
    |> Repo.all()
    |> Enum.filter(&Scope.allows?(scope, %{category_key: &1.category_id, trait_id: &1.id}))
    |> MapSet.new(& &1.id)
  end

  defp take(rows, :all), do: rows
  defp take(rows, limit), do: Enum.take(rows, limit)

  defp with_questions(rows) do
    questions = rows |> Enum.map(& &1.id) |> question_texts()
    Enum.map(rows, &Map.put(&1, :question_text, questions[&1.id]))
  end

  # Some parents have no skip answer, or must be answered.
  defp with_skips(rows) do
    skips = rows |> Enum.map(& &1.id) |> Traits.active_skipped_child_id_by_parent()
    Enum.map(rows, &Map.put(&1, :skippable?, is_map_key(skips, &1.id)))
  end

  @doc "Survey question markup by parent id: the oldest one when there are several."
  def question_texts(trait_ids) do
    from(sq in "survey_questions",
      where: sq.trait_id in ^trait_ids and not is_nil(sq.text),
      order_by: [asc: sq.trait_id, asc: sq.id],
      distinct: sq.trait_id,
      select: {sq.trait_id, sq.text}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp present(row, url_style) do
    %{
      id: row.id,
      name: row.name,
      prompt: prompt(row),
      category_id: row.category_id,
      category: row.category_name,
      reason: row.second_chance || reason(row),
      returning?: row.second_chance != nil,
      skippable?: row.skippable?,
      sensitivity: row.sensitivity,
      url: TagIntegrity.trait_builder_url(row.id, url_style)
    }
  end

  defp prompt(row) do
    [row.builder_headline, card_question(row.question_text), row.name]
    |> Enum.find(&(is_binary(&1) and String.trim(&1) != ""))
  end

  # Form directions mean nothing on a card, where there is nothing to select.
  # The Edit Tag window still shows the question as written.
  defp card_question(html) do
    with text when is_binary(text) <- plain_text(html) do
      text
      |> String.replace(~r/\s*\((?:select|check|click|choose)\b[^)]*\)\.?/i, "")
      |> String.replace(~r/(?<=[.?!…])\s*(?:select|check|click) (?:all|any) that apply\b.*$/i, "")
      |> String.trim()
    end
  end

  # Only facts about the person's own MeFile or the question itself. Demand is
  # left out: naming it would tell people which answers bring sponsors.
  defp reason(%{essential?: true}), do: "One of your Essentials"
  defp reason(%{related?: true}), do: "Goes with tags you already have"

  defp reason(%{input_type: "single_select", option_count: count}) when count <= 6,
    do: "Quick tag"

  defp reason(_row), do: nil

  @doc "Question text without its markup."
  def plain_text(nil), do: nil

  def plain_text(html) when is_binary(html) do
    html
    |> String.replace(~r/<[^>]*>/, " ")
    |> String.replace("&nbsp;", " ")
    |> String.replace("&#39;", "'")
    |> String.replace("&quot;", "\"")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&amp;", "&")
    |> String.replace(~r/\s+/, " ")
    |> String.replace(~r/\s+([?.,!])/, "\\1")
    |> String.trim()
  end
end
