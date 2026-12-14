defmodule QlariusWeb.WalletBalanceSyncHooksWelcomeTest do
  use QlariusWeb.ConnCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.Onboarding.ContentWelcome
  alias Qlarius.Wallets.MeFileStatsBroadcaster
  alias QlariusWeb.WalletBalanceSync

  @moduletag :capture_log

  describe "welcome ads live refresh plumbing" do
    test "offer/stats PubSub messages are wallet sync messages and snapshot is readable" do
      {:ok, %{me_file: me_file}} =
        Accounts.register_new_user(%{
          alias: "welcome-ads-#{System.unique_integer([:positive])}",
          date_of_birth: ~D[1990-01-01],
          mobile_number: "+1555010#{:rand.uniform(8999) + 1000}"
        })

      me_file_id = me_file.id
      snap = ContentWelcome.snapshot(me_file)
      assert is_integer(snap.ads_count)
      assert is_boolean(snap.ads_pending?)
      assert is_boolean(snap.ads_positive?)

      assert WalletBalanceSync.sync_message?({:me_file_offers_updated, me_file_id})
      assert WalletBalanceSync.sync_message?({:me_file_stats_updated, me_file_id})

      MeFileStatsBroadcaster.subscribe_to_me_file_stats(me_file_id)
      MeFileStatsBroadcaster.broadcast_offers_updated(me_file_id)
      assert_receive {:me_file_offers_updated, ^me_file_id}, 1_000
    end
  end
end
