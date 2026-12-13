defmodule Qlarius.Onboarding.SetupPauseTest do
  use Qlarius.DataCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.Accounts.SignupEvents
  alias Qlarius.Qai.Onboarding
  alias Qlarius.Jobs.AdvanceQaiOnboardingWorker
  alias Qlarius.Jobs.SendQaiCheckInWorker
  alias Qlarius.Nudges
  alias Qlarius.Onboarding.SetupPause
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Repo

  test "Later pauses Home nudges and a queued onboarding advance through the local day" do
    {:ok, %{me_file: me_file, user: user}} =
      Accounts.register_new_user(%{alias: "pause-#{System.unique_integer([:positive])}"})

    user = %{user | timezone: "America/Chicago"}
    now = ~U[2026-06-01 18:00:00Z]
    {:ok, until} = SetupPause.defer_for_local_day(me_file, user, now)

    assert DateTime.compare(until, ~U[2026-06-02 05:00:00Z]) == :eq
    assert SetupPause.active?(me_file.id, ~U[2026-06-02 04:59:00Z])
    refute SetupPause.active?(me_file.id, ~U[2026-06-02 05:00:00Z])
    assert Nudges.for_home(me_file, 0, now) == []

    until_iso = DateTime.to_iso8601(DateTime.add(now, 3600, :second))

    connection =
      %Connection{}
      |> Connection.changeset(%{
        me_file_id: me_file.id,
        provider: "local",
        status: "active",
        onboarding_state: %{
          "status" => "in_progress",
          "setup_deferred_until" => until_iso
        }
      })
      |> Repo.insert!()

    assert SetupPause.connection_paused?(connection, now)

    assert AdvanceQaiOnboardingWorker.perform(%Oban.Job{
             args: %{"connection_id" => connection.id, "trigger" => "ads_collected"}
           }) == :ok
  end

  test "Later holds a maintenance reminder and still allows a requested reply or ad alert" do
    {:ok, %{me_file: me_file, user: user}} =
      Accounts.register_new_user(%{alias: "quiet-#{System.unique_integer([:positive])}"})

    now = DateTime.utc_now() |> DateTime.truncate(:second)
    quiet_since = DateTime.add(now, -40 * 86_400, :second)
    until = DateTime.add(now, 3600, :second)

    paused =
      %Connection{}
      |> Connection.changeset(%{
        me_file_id: me_file.id,
        provider: "local",
        status: "active",
        connected_at: quiet_since,
        onboarding_state: %{"setup_deferred_until" => DateTime.to_iso8601(until)}
      })
      |> Repo.insert!()

    assert SetupPause.blocks_delivery?(paused, :maintenance_reminder, now)
    assert SetupPause.blocks_delivery?(paused, :onboarding_reminder, now)
    refute SetupPause.blocks_delivery?(paused, :requested_reply, now)
    refute SetupPause.blocks_delivery?(paused, :ad_alert, now)

    assert SendQaiCheckInWorker.select_compelling_checkin(paused, me_file, user, user, now) ==
             nil

    open = %{paused | onboarding_state: %{}}

    assert {_kind, _onboarding?, body} =
             SendQaiCheckInWorker.select_compelling_checkin(open, me_file, user, user, now)

    assert is_binary(body)
  end

  test "marking a setup step done records that milestone once" do
    {:ok, %{me_file: me_file}} =
      Accounts.register_new_user(%{alias: "step-#{System.unique_integer([:positive])}"})

    connection =
      %Connection{}
      |> Connection.changeset(%{
        me_file_id: me_file.id,
        provider: "local",
        status: "active",
        connected_at: DateTime.utc_now() |> DateTime.truncate(:second),
        onboarding_state: %{"status" => "in_progress", "steps" => %{}}
      })
      |> Repo.insert!()

    assert {:ok, _, _} = Onboarding.update_step(connection, me_file, "install_app", "done")
    assert SignupEvents.recorded?(:milestone_completed, "step-#{me_file.id}-install_app")

    assert {:ok, _, _} = Onboarding.update_step(connection, me_file, "install_app", "done")
    assert SignupEvents.recorded?(:milestone_completed, "step-#{me_file.id}-install_app")
  end
end
