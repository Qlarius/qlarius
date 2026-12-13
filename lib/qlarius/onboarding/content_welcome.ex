defmodule Qlarius.Onboarding.ContentWelcome do
  @moduledoc false

  alias Qlarius.Qai.Onboarding
  alias Qlarius.Qlink.Urls
  alias Qlarius.Sponster.Offers
  alias Qlarius.Wallets
  alias Qlarius.YouData.MeFiles.MeFile

  @actions ~w(content setup)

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
    _ ->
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

  def snapshot(_) do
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

  def content_return_path(intent, fallback \\ nil) do
    path =
      cond do
        is_map(intent) and is_binary(intent["return_to"]) -> intent["return_to"]
        is_binary(fallback) -> fallback
        true -> nil
      end

    case Urls.sanitize_return_to(path) do
      nil -> nil
      safe -> if String.starts_with?(safe, "/connect"), do: nil, else: safe
    end
  end

  def handoff_url(action, return_to) when action in @actions do
    query =
      [{"from", "content_welcome"}, {"next", action}]
      |> then(fn q ->
        case content_return_path(%{"return_to" => return_to}) do
          nil -> q
          path -> [{"return_to", path} | q]
        end
      end)
      |> Enum.reverse()
      |> URI.encode_query()

    Urls.public_app_url("/home?" <> query)
  end

  def handoff_url(_, return_to), do: handoff_url("content", return_to)

  def sanitize_action(action) when action in @actions, do: action
  def sanitize_action("content"), do: "content"
  def sanitize_action("setup"), do: "setup"
  def sanitize_action(_), do: "content"
end
