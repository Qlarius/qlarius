defmodule Qlarius.Onboarding.ContentWelcome do
  @moduledoc false

  alias Qlarius.Qai.Onboarding
  alias Qlarius.Qlink.Urls
  alias Qlarius.Sponster.Offers
  alias Qlarius.Wallets
  alias Qlarius.YouData.MeFiles.MeFile

  @actions ~w(content setup)
  @widget_prefixes ["/widgets/"]
  @blocked_path_prefixes ["/connect", "/login", "/register", "/auth/", "/auto_login/"]
  @max_origin_length 2048

  def snapshot(%MeFile{} = me_file) do
    funds = Wallets.available_to_spend(me_file) || Decimal.new("0.00")
    ads_amount = Offers.total_active_offer_amount(me_file) || Decimal.new("0.00")
    ads_count = Onboarding.live_ad_count(me_file.id)

    %{
      funds: funds,
      funds_positive?: Decimal.compare(funds, 0) == :gt,
      ads_amount: ads_amount,
      ads_count: ads_count,
      ads_positive?: ads_count > 0 and Decimal.compare(ads_amount, 0) == :gt,
      ads_pending?: ads_count == 0
    }
  rescue
    _ -> empty_snapshot()
  end

  def snapshot(_), do: empty_snapshot()

  @doc """
  Resolves where the visitor came from after content/publisher signup.

  Prefers a trusted absolute publisher `origin_url` (from embed `host_url`).
  Falls back to a safe same-app path. Never returns an internal widget path.
  """
  def resolve_destination(opts \\ []) when is_list(opts) do
    intent = Keyword.get(opts, :intent)
    path = Keyword.get(opts, :path)
    origin = Keyword.get(opts, :origin_url)

    cond do
      url = sanitize_origin_url(origin) ->
        {:origin, url}

      safe = content_return_path(intent, path) ->
        {:path, safe}

      true ->
        :none
    end
  end

  def content_return_path(intent, fallback \\ nil) do
    path =
      cond do
        is_map(intent) and is_binary(intent["return_to"]) -> intent["return_to"]
        is_binary(fallback) -> fallback
        true -> nil
      end

    case Urls.sanitize_return_to(path) do
      nil ->
        nil

      safe ->
        if widget_or_auth_path?(safe), do: nil, else: safe
    end
  end

  @doc """
  Absolute publisher page URL from embed `host_url` / Connect `origin_url`.

  Allows only http(s), rejects credentials, javascript, and oversized values.
  This is the same trusted host_url the tipjar script already stamps from
  `document.URL` on the publisher page — not an open redirect from free text.
  """
  def sanitize_origin_url(url) when is_binary(url) do
    trimmed = String.trim(url)

    with true <- byte_size(trimmed) > 0 and byte_size(trimmed) <= @max_origin_length,
         %URI{scheme: scheme, host: host, userinfo: nil} = uri when scheme in ["http", "https"] <-
           URI.parse(trimmed),
         true <- is_binary(host) and host != "",
         true <- not String.contains?(host, [" ", "\n", "\r", "\t"]),
         rebuilt when is_binary(rebuilt) <- URI.to_string(%{uri | fragment: nil}) do
      rebuilt
    else
      _ -> nil
    end
  end

  def sanitize_origin_url(_), do: nil

  def handoff_url(action, destination) when action in @actions do
    query =
      [{"from", "content_welcome"}, {"next", action}]
      |> put_destination_query(normalize_destination(destination))
      |> URI.encode_query()

    Urls.public_app_url("/home?" <> query)
  end

  def handoff_url(_, destination), do: handoff_url("content", destination)

  def sanitize_action(action) when action in @actions, do: action
  def sanitize_action("content"), do: "content"
  def sanitize_action("setup"), do: "setup"
  def sanitize_action(_), do: "content"

  def destination_href({:origin, url}), do: url
  def destination_href({:path, path}), do: path
  def destination_href(_), do: nil

  def original_tab_only?(:none), do: true
  def original_tab_only?(_), do: false

  defp normalize_destination({:origin, url}), do: {:origin, url}
  defp normalize_destination({:path, path}), do: {:path, path}
  defp normalize_destination(:none), do: :none

  defp normalize_destination(path) when is_binary(path) do
    case content_return_path(%{"return_to" => path}) do
      nil -> :none
      safe -> {:path, safe}
    end
  end

  defp normalize_destination(_), do: :none

  defp put_destination_query(query, {:path, path}), do: [{"return_to", path} | query]
  defp put_destination_query(query, {:origin, url}), do: [{"origin_url", url} | query]
  defp put_destination_query(query, :none), do: query

  defp widget_or_auth_path?(path) when is_binary(path) do
    [route | _] = String.split(path, "?", parts: 2)

    Enum.any?(@widget_prefixes, &String.starts_with?(route, &1)) or
      Enum.any?(@blocked_path_prefixes, &String.starts_with?(route, &1))
  end

  defp empty_snapshot do
    zero = Decimal.new("0.00")

    %{
      funds: zero,
      funds_positive?: false,
      ads_amount: zero,
      ads_count: 0,
      ads_positive?: false,
      ads_pending?: true
    }
  end
end
