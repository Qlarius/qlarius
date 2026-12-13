defmodule Qlarius.Onboarding.SetupPause do
  @moduledoc false

  import Ecto.Query

  alias Qlarius.Nudges.MeFileNudge
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Repo

  @nudge_key "setup_later"

  def defer_for_local_day(me_file, user, now \\ DateTime.utc_now()) do
    until = local_day_end(user, now) |> DateTime.truncate(:second)
    now = DateTime.truncate(now, :second)

    Repo.insert!(
      %MeFileNudge{
        me_file_id: me_file.id,
        nudge_key: @nudge_key,
        dismissed_at: now,
        dismissed_until: until,
        dismissed_count: 1
      },
      on_conflict: [
        inc: [dismissed_count: 1],
        set: [dismissed_at: now, dismissed_until: until, updated_at: now]
      ],
      conflict_target: [:me_file_id, :nudge_key]
    )

    if connection = Messaging.get_connection_by_me_file(me_file.id) do
      state =
        (connection.onboarding_state || %{})
        |> Map.put("setup_deferred_until", DateTime.to_iso8601(until))

      Messaging.update_connection(connection, %{onboarding_state: state})
    end

    {:ok, until}
  end

  def active?(me_file_id, now \\ DateTime.utc_now()) when is_integer(me_file_id) do
    nudge_paused?(me_file_id, now) or connection_row_paused?(me_file_id, now)
  end

  def connection_paused?(connection, now \\ DateTime.utc_now())

  def connection_paused?(%Connection{} = connection, now) do
    iso_in_future?(connection.onboarding_state["setup_deferred_until"], now)
  end

  def connection_paused?(_, _), do: false

  def blocks_delivery?(%Connection{} = connection, kind, now \\ DateTime.utc_now()) do
    case kind do
      :requested_reply -> false
      :ad_alert -> false
      :onboarding_reminder -> connection_paused?(connection, now)
      :maintenance_reminder -> connection_paused?(connection, now)
      _ -> false
    end
  end

  def local_day_end(user, now \\ DateTime.utc_now()) do
    tz = user && user.timezone

    with true <- is_binary(tz),
         true <- tz != "",
         {:ok, local} <- DateTime.shift_zone(now, tz) do
      tomorrow = Date.add(DateTime.to_date(local), 1)
      DateTime.new!(tomorrow, ~T[00:00:00], tz) |> DateTime.shift_zone!("Etc/UTC")
    else
      _ -> DateTime.add(now, 24 * 60 * 60, :second)
    end
  end

  defp nudge_paused?(me_file_id, now) do
    until =
      from(n in MeFileNudge,
        where: n.me_file_id == ^me_file_id and n.nudge_key == @nudge_key,
        select: n.dismissed_until
      )
      |> Repo.one()

    match?(%DateTime{}, until) and DateTime.compare(now, until) == :lt
  end

  defp connection_row_paused?(me_file_id, now) do
    case Messaging.get_connection_by_me_file(me_file_id) do
      %Connection{} = connection -> connection_paused?(connection, now)
      _ -> false
    end
  end

  defp iso_in_future?(value, now) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, until, _} -> DateTime.compare(now, until) == :lt
      _ -> false
    end
  end

  defp iso_in_future?(_, _), do: false
end
