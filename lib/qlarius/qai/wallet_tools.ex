defmodule Qlarius.Qai.WalletTools do
  @moduledoc """
  Shared wallet balance and wallet/ad-history tools for both Qai Messages and
  in-app Web Qai. Strictly scoped to the active `MeFile`'s own `LedgerHeader`.
  """

  import Ecto.Query

  alias Qlarius.DateTime, as: QlariusDateTime
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.CampaignFilters
  alias Qlarius.Sponster.{Offer, Offers}
  alias Qlarius.Wallets
  alias Qlarius.Wallets.{LedgerEntry, LedgerHeader}
  alias Qlarius.YouData.MeFiles.MeFile

  @max_scan_rows 200
  @default_days 30
  @max_days 365
  @default_limit 15
  @max_limit 25

  @stop_words MapSet.new(~w(
    a an the that this those these it its
    ad ads offer offers
    saw seen watch watched view viewed click clicked
    was were is are be been
    what who which where when how
    i me my we our you your
    from for of in on at to with about by
    yesterday today ago last recent recently
  ))

  def definitions do
    [
      %{
        name: "get_wallet_summary",
        description:
          "Fetch the user's current Qadabra wallet balance (available to spend, earned activity balance, credit allowance, cash-out eligible) along with any live Sponster ad offers they can view to add to their wallet.",
        input_schema: %{
          type: "object",
          properties: %{}
        }
      },
      %{
        name: "search_wallet_history",
        description:
          "Search the user's recent wallet ledger and Sponster ad history (business/brand names, ad titles, ad copy, categories, websites, tips, Tiqit purchases, earnings, and dates). Use for questions like 'what was that Thai restaurant I saw yesterday?', 'what ads did I watch this week?', or 'how much did I earn recently?'.",
        input_schema: %{
          type: "object",
          properties: %{
            query: %{
              type: "string",
              description:
                "Optional keywords to match against business/marketer names, ad titles, ad copy, ad categories, websites, descriptions, or Tiqit titles (e.g. 'thai restaurant', 'coffee', 'tip')."
            },
            days: %{
              type: "integer",
              description:
                "Optional lookback window in days (1-365, default 30). Use 2-3 for 'yesterday' or 7 for 'this week'."
            },
            date_from: %{
              type: "string",
              description: "Optional start date in YYYY-MM-DD (user's local timezone)."
            },
            date_to: %{
              type: "string",
              description: "Optional end date in YYYY-MM-DD (user's local timezone)."
            },
            entry_type: %{
              type: "string",
              enum: ["all", "ads", "earnings", "spending"],
              description:
                "Filter by entry type: 'ads' (Sponster ads viewed), 'earnings' (credits/payouts), 'spending' (tips/Tiqits/debits), or 'all' (default)."
            },
            limit: %{
              type: "integer",
              description: "Maximum items to return (1-25, default 15)."
            }
          }
        }
      }
    ]
  end

  def handle(name, me_file, user, input, opts \\ [])

  def handle("get_wallet_summary", %MeFile{} = me_file, _user, _input, opts) do
    surface = Keyword.get(opts, :surface, :messages)
    summary = Wallets.consumer_wallet_summary(me_file)
    ads = live_ads_summary(me_file, surface)

    payload = %{
      available_to_spend: format_money(summary.available_to_spend),
      earned_balance: format_money(summary.activity_balance),
      credit_allowance: format_money(summary.credit_allowance),
      cash_out_eligible: format_money(summary.cash_out_eligible),
      wallet_url: surface_url("/wallet", "/go/wallet", surface),
      available_ads: ads
    }

    {Jason.encode!(payload), false}
  end

  def handle("search_wallet_history", %MeFile{} = me_file, user, input, opts) do
    surface = Keyword.get(opts, :surface, :messages)
    now_utc = Keyword.get(opts, :now) || DateTime.utc_now()
    user_for_tz = user || preload_user(me_file)
    now_local = QlariusDateTime.to_user_timezone(now_utc, user_for_tz)
    today_local = DateTime.to_date(now_local)

    days = clamp_int(input["days"], 1, @max_days, @default_days)
    limit = clamp_int(input["limit"], 1, @max_limit, @default_limit)
    entry_type = normalize_entry_type(input["entry_type"])
    query_str = normalize_query(input["query"])

    date_from = parse_date(input["date_from"]) || Date.add(today_local, -days)
    date_to = parse_date(input["date_to"]) || today_local

    # Widen UTC SQL bounds by 1 day on each side so timezone offsets never clip local dates.
    utc_from = NaiveDateTime.new!(Date.add(date_from, -1), ~T[00:00:00])
    utc_to = NaiveDateTime.new!(Date.add(date_to, 1), ~T[23:59:59])

    entries = load_ledger_entries(me_file.id, utc_from, utc_to)

    decorated =
      entries
      |> Enum.map(&decorate_entry(&1, user_for_tz, today_local))
      |> Enum.filter(fn item ->
        Date.compare(item.local_date, date_from) != :lt and
          Date.compare(item.local_date, date_to) != :gt and
          matches_entry_type?(item, entry_type)
      end)

    grouped = group_ad_phases(decorated)
    matched = filter_by_query(grouped, query_str)

    {total_earned, total_spent} = summarize_amounts(matched)

    payload = %{
      current_local_date: Date.to_iso8601(today_local),
      date_from: Date.to_iso8601(date_from),
      date_to: Date.to_iso8601(date_to),
      query: query_str,
      entry_type: entry_type,
      matched_count: length(matched),
      total_earned: format_money(total_earned),
      total_spent: format_money(total_spent),
      wallet_url: surface_url("/wallet", "/go/wallet", surface),
      items: matched |> Enum.take(limit) |> Enum.map(&format_output_item/1)
    }

    {Jason.encode!(payload), false}
  end

  defp live_ads_summary(%MeFile{} = me_file, surface) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    active_offers =
      from(o in Offer,
        join: c in assoc(o, :campaign),
        as: :campaign,
        where: o.me_file_id == ^me_file.id and o.is_current == true,
        order_by: [desc: o.offer_amt]
      )
      |> CampaignFilters.live_now(now)
      |> Repo.all()

    total_value = Offers.total_active_offer_amount(me_file) || Decimal.new("0.00")

    %{
      ad_count: length(active_offers),
      total_value: format_money(total_value),
      ads_url: surface_url("/ads", "/go/ads", surface)
    }
  end

  defp load_ledger_entries(me_file_id, utc_from, utc_to) do
    case Repo.get_by(LedgerHeader, me_file_id: me_file_id) do
      nil ->
        []

      %LedgerHeader{id: header_id} ->
        from(e in LedgerEntry,
          where:
            e.ledger_header_id == ^header_id and
              e.created_at >= ^utc_from and
              e.created_at <= ^utc_to,
          order_by: [desc: e.created_at, desc: e.id],
          limit: ^@max_scan_rows,
          preload: [
            ad_event: [
              campaign: :marketer,
              media_piece: :ad_category
            ],
            tiqit: [:content_piece, :content_group, :catalog]
          ]
        )
        |> Repo.all()
    end
  end

  defp decorate_entry(%LedgerEntry{} = entry, user_for_tz, today_local) do
    local_dt =
      if entry.created_at do
        QlariusDateTime.to_user_timezone(entry.created_at, user_for_tz)
      else
        QlariusDateTime.to_user_timezone(DateTime.utc_now(), user_for_tz)
      end

    local_date = DateTime.to_date(local_dt)
    ad_event = entry.ad_event
    media_piece = ad_event && ad_event.media_piece
    marketer = ad_event && ad_event.campaign && ad_event.campaign.marketer
    ad_category = media_piece && media_piece.ad_category

    tiqit = entry.tiqit

    tiqit_title =
      cond do
        tiqit && tiqit.content_piece && present?(tiqit.content_piece.title) ->
          tiqit.content_piece.title

        tiqit && tiqit.content_group && present?(tiqit.content_group.title) ->
          tiqit.content_group.title

        tiqit && tiqit.catalog && present?(tiqit.catalog.name) ->
          tiqit.catalog.name

        true ->
          nil
      end

    type =
      cond do
        not is_nil(ad_event) -> "ad"
        not is_nil(tiqit) -> "tiqit"
        String.downcase(entry.description || "") =~ "tip" -> "tip"
        Decimal.compare(entry.amt || Decimal.new(0), Decimal.new(0)) == :lt -> "debit"
        true -> "credit"
      end

    website =
      first_present([
        media_piece && media_piece.display_url,
        ad_event && ad_event.url,
        media_piece && media_piece.jump_url,
        marketer && marketer.business_url
      ])

    category_text =
      first_present([
        ad_category && ad_category.ad_label,
        ad_category && ad_category.category_name
      ])

    %{
      id: entry.id,
      amt: entry.amt || Decimal.new("0.00"),
      local_dt: local_dt,
      local_date: local_date,
      relative_day: relative_day_label(local_date, today_local),
      type: type,
      description: entry.description,
      meta_1: entry.meta_1,
      ad_group_key:
        if ad_event do
          {:ad, ad_event.offer_id || ad_event.media_piece_id || entry.id, local_date}
        else
          {:entry, entry.id}
        end,
      business_name: marketer && marketer.business_name,
      ad_title: media_piece && media_piece.title,
      ad_copy: truncate_text(media_piece && media_piece.body_copy, 220),
      ad_category: category_text,
      ad_category_full:
        [ad_category && ad_category.ad_label, ad_category && ad_category.category_name]
        |> Enum.filter(&present?/1)
        |> Enum.uniq()
        |> Enum.join(" "),
      website: website,
      tiqit_title: tiqit_title
    }
  end

  # Combines multi-phase Sponster ledger entries (e.g. tap + jump + collect) for
  # the same offer/ad on the same day into one clean entry with summed earnings.
  defp group_ad_phases(items) do
    {order, grouped_map} =
      Enum.reduce(items, {[], %{}}, fn item, {keys, acc} ->
        key = item.ad_group_key

        case Map.get(acc, key) do
          nil ->
            {[key | keys], Map.put(acc, key, item)}

          existing ->
            merged = %{
              existing
              | amt: Decimal.add(existing.amt, item.amt),
                business_name: existing.business_name || item.business_name,
                ad_title: existing.ad_title || item.ad_title,
                ad_copy: existing.ad_copy || item.ad_copy,
                ad_category: existing.ad_category || item.ad_category,
                website: existing.website || item.website
            }

            {keys, Map.put(acc, key, merged)}
        end
      end)

    order
    |> Enum.reverse()
    |> Enum.map(&Map.fetch!(grouped_map, &1))
  end

  defp filter_by_query(items, nil), do: items

  defp filter_by_query(items, query_str) do
    tokens = tokenize_query(query_str)

    if tokens == [] do
      items
    else
      scored =
        Enum.map(items, fn item ->
          haystack = searchable_blob(item)
          hits = Enum.count(tokens, &String.contains?(haystack, &1))
          {item, hits}
        end)

      full_matches =
        scored
        |> Enum.filter(fn {_item, hits} -> hits == length(tokens) end)
        |> Enum.map(&elem(&1, 0))

      if full_matches != [] do
        full_matches
      else
        scored
        |> Enum.filter(fn {_item, hits} -> hits > 0 end)
        |> Enum.sort_by(fn {item, hits} -> {-hits, -DateTime.to_unix(item.local_dt)} end)
        |> Enum.map(&elem(&1, 0))
      end
    end
  end

  defp tokenize_query(query_str) do
    raw_tokens =
      query_str
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9\s]/u, " ")
      |> String.split(~r/\s+/, trim: true)
      |> Enum.uniq()

    filtered =
      Enum.reject(raw_tokens, fn token ->
        String.length(token) < 2 or MapSet.member?(@stop_words, token)
      end)

    if filtered == [], do: raw_tokens, else: filtered
  end

  defp searchable_blob(item) do
    [
      item.business_name,
      item.ad_title,
      item.ad_copy,
      item.ad_category_full,
      item.website,
      item.description,
      item.meta_1,
      item.tiqit_title,
      item.type
    ]
    |> Enum.filter(&present?/1)
    |> Enum.join(" ")
    |> String.downcase()
  end

  defp matches_entry_type?(item, "ads"), do: item.type == "ad"

  defp matches_entry_type?(item, "earnings"),
    do: Decimal.compare(item.amt, Decimal.new(0)) == :gt

  defp matches_entry_type?(item, "spending"),
    do: Decimal.compare(item.amt, Decimal.new(0)) == :lt

  defp matches_entry_type?(_item, _all), do: true

  defp summarize_amounts(items) do
    zero = Decimal.new("0.00")

    Enum.reduce(items, {zero, zero}, fn item, {earned, spent} ->
      case Decimal.compare(item.amt, zero) do
        :gt -> {Decimal.add(earned, item.amt), spent}
        :lt -> {earned, Decimal.add(spent, Decimal.negate(item.amt))}
        :eq -> {earned, spent}
      end
    end)
  end

  defp format_output_item(item) do
    base = %{
      date: QlariusDateTime.format_datetime(item.local_dt, :standard),
      relative_day: item.relative_day,
      type: item.type,
      amount: format_signed_money(item.amt),
      description: item.description
    }

    base
    |> maybe_put(:business_name, item.business_name)
    |> maybe_put(:ad_title, item.ad_title)
    |> maybe_put(:ad_copy, item.ad_copy)
    |> maybe_put(:ad_category, item.ad_category)
    |> maybe_put(:website, item.website)
    |> maybe_put(:tiqit_title, item.tiqit_title)
  end

  defp relative_day_label(local_date, today_local) do
    case Date.diff(today_local, local_date) do
      0 -> "today"
      1 -> "yesterday"
      n when n > 1 and n <= 14 -> "#{n} days ago"
      _ -> Date.to_iso8601(local_date)
    end
  end

  defp format_money(%Decimal{} = dec) do
    "$" <> Decimal.to_string(Decimal.round(dec, 2), :normal)
  end

  defp format_money(_), do: "$0.00"

  defp format_signed_money(%Decimal{} = dec) do
    case Decimal.compare(dec, Decimal.new(0)) do
      :lt -> "-" <> format_money(Decimal.negate(dec))
      :gt -> "+" <> format_money(dec)
      :eq -> "$0.00"
    end
  end

  defp surface_url(_web_path, msg_path, :messages), do: public_url(msg_path)
  defp surface_url(web_path, _msg_path, :web), do: web_path

  defp public_url(path) do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}#{path}"
  end

  defp preload_user(%MeFile{user: %Qlarius.Accounts.User{} = u}), do: u

  defp preload_user(%MeFile{} = me_file) do
    Repo.preload(me_file, :user).user
  end

  defp normalize_entry_type(t) when t in ["all", "ads", "earnings", "spending"], do: t
  defp normalize_entry_type(_), do: "all"

  defp normalize_query(q) when is_binary(q) do
    case String.trim(q) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_query(_), do: nil

  defp parse_date(str) when is_binary(str) do
    case Date.from_iso8601(String.trim(str)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp parse_date(_), do: nil

  defp clamp_int(n, min_v, max_v, _default) when is_integer(n), do: n |> max(min_v) |> min(max_v)

  defp clamp_int(str, min_v, max_v, default) when is_binary(str) do
    case Integer.parse(String.trim(str)) do
      {n, ""} -> clamp_int(n, min_v, max_v, default)
      _ -> default
    end
  end

  defp clamp_int(_, _min_v, _max_v, default), do: default

  defp truncate_text(nil, _max), do: nil

  defp truncate_text(text, max) when is_binary(text) do
    trimmed = String.trim(text)

    if String.length(trimmed) > max do
      String.slice(trimmed, 0, max - 1) <> "…"
    else
      if trimmed == "", do: nil, else: trimmed
    end
  end

  defp first_present(list), do: Enum.find(list, &present?/1)

  defp present?(val) when is_binary(val), do: String.trim(val) != ""
  defp present?(_), do: false

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)
end
