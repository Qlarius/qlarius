defmodule Qlarius.Onboarding.SetupPauseTest do
  use Qlarius.DataCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.Jobs.AdvanceQaiOnboardingWorker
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
end
