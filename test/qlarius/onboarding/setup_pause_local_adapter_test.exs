defmodule Qlarius.Onboarding.SetupPauseLocalAdapterTest do
  use Qlarius.DataCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.Jobs.SendQaiCheckInWorker
  alias Qlarius.Onboarding.SetupPause
  alias Qlarius.Qai.Messaging.Adapters.Local
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Repo

  setup do
    Local.clear()
    :ok
  end

  test "Later skips a maintenance check-in on the local adapter and still allows a requested reply" do
    {:ok, %{me_file: me_file, user: user}} =
      Accounts.register_new_user(%{
        alias: "local-adapter-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+1555010#{:rand.uniform(8999) + 1000}"
      })

    now = DateTime.utc_now() |> DateTime.truncate(:second)
    quiet_since = DateTime.add(now, -40 * 86_400, :second)
    until = DateTime.add(now, 3600, :second)
    phone = user.mobile_number_encrypted

    connection =
      %Connection{}
      |> Connection.changeset(%{
        me_file_id: me_file.id,
        provider: "local",
        status: "active",
        connected_at: quiet_since,
        last_inbound_at: quiet_since,
        last_outbound_at: quiet_since,
        onboarding_state: %{"setup_deferred_until" => DateTime.to_iso8601(until)}
      })
      |> Repo.insert!()

    before = length(Local.list_messages(phone))

    assert SendQaiCheckInWorker.select_compelling_checkin(
             connection,
             me_file,
             user,
             user,
             now
           ) == nil

    assert SetupPause.blocks_delivery?(connection, :maintenance_reminder, now)
    refute SetupPause.blocks_delivery?(connection, :requested_reply, now)
    refute SetupPause.blocks_delivery?(connection, :ad_alert, now)

    assert {:ok, _} =
             Local.send_message(phone, "requested reply while Later is active")

    after_msgs = Local.list_messages(phone)
    assert length(after_msgs) == before + 1
    assert List.last(after_msgs).content == "requested reply while Later is active"
    assert List.last(after_msgs).status == "delivered"
  end
end
