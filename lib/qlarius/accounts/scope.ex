defmodule Qlarius.Accounts.Scope do
  @moduledoc """
  Defines the scope of the caller to be used throughout the app.

  The `Qlarius.Accounts.UserScope` allows public interfaces to receive
  information about the caller, such as if the call is initiated from an
  end-user, and if so, which user. Additionally, such a scope can carry fields
  such as "super user" or other privileges for use as authorization, or to
  ensure specific code paths can only be access for a given scope.

  It is useful for logging as well as for scoping pubsub subscriptions and
  broadcasts when a caller subscribes to an interface or performs a particular
  action.

  Feel free to extend the fields on this struct to fit the needs of
  growing application requirements.
  """

  alias Qlarius.Accounts.User
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.Sponster.Offers
  alias Qlarius.Tiqit.Arcade.Arcade
  alias Qlarius.Repo
  alias Qlarius.Wallets

  defstruct true_user: nil,
            user: nil,
            wallet_balance: nil,
            available_to_tip: nil,
            offered_amount: nil,
            ads_count: nil,
            three_tap_ad_count: nil,
            video_ad_count: nil,
            home_zip: nil,
            tag_count: nil,
            trait_count: nil,
            pending_referral_clicks_count: nil,
            active_tiqit_count: 0

  @doc """
  Creates a scope for the given user.

  Returns nil if no user is given.
  """
  def for_user(user) do
    # Session mount preloads `me_file.ledger_header` and that same struct
    # stays on `true_user` for the life of the LiveView. A plain preload
    # would keep that header, so a stats refresh after an ad collect would
    # paint the balance from page load. Force the reload.
    proxy_user =
      user
      |> User.active_proxy_user_or_self()
      |> Repo.preload([me_file: :ledger_header], force: true)

    summary = Wallets.consumer_wallet_summary(proxy_user.me_file)
    proxy_user = sync_ledger_balance(proxy_user, summary.activity_balance)

    case proxy_user.me_file do
      nil ->
        %__MODULE__{
          true_user: user,
          user: proxy_user,
          home_zip: "NO ZIP",
          ads_count: 0,
          three_tap_ad_count: 0,
          video_ad_count: 0,
          trait_count: 0,
          tag_count: 0,
          wallet_balance: summary.available_to_spend,
          available_to_tip: summary.available_to_tip,
          offered_amount: Decimal.new("0.00"),
          pending_referral_clicks_count: 0,
          active_tiqit_count: Arcade.count_active_tiqits(proxy_user)
        }

      me_file ->
        %__MODULE__{
          true_user: user,
          user: proxy_user,
          home_zip: MeFile.home_zip(me_file),
          ads_count: MeFile.ad_offer_count(me_file),
          three_tap_ad_count: MeFile.three_tap_ad_offer_count(me_file),
          video_ad_count: MeFile.video_ad_offer_count(me_file),
          trait_count: MeFile.trait_tag_count(me_file),
          tag_count: MeFile.tag_count(me_file),
          wallet_balance: summary.available_to_spend,
          available_to_tip: summary.available_to_tip,
          offered_amount: Offers.total_active_offer_amount(me_file),
          pending_referral_clicks_count:
            Qlarius.Referrals.get_pending_clicks_for_me_file(me_file),
          active_tiqit_count: Arcade.count_active_tiqits(proxy_user)
        }
    end
  end

  def put_wallet(%__MODULE__{} = scope, spendable, tippable) do
    %{scope | wallet_balance: spendable, available_to_tip: tippable}
  end

  def put_wallet(scope, spendable, tippable) when is_map(scope) do
    scope
    |> Map.put(:wallet_balance, spendable)
    |> Map.put(:available_to_tip, tippable)
  end

  defp sync_ledger_balance(%User{me_file: %{ledger_header: lh} = mf} = user, balance)
       when not is_nil(lh) do
    %{user | me_file: %{mf | ledger_header: %{lh | balance: balance}}}
  end

  defp sync_ledger_balance(user, _balance), do: user
end
