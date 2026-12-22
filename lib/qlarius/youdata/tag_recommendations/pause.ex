defmodule Qlarius.YouData.TagRecommendations.Pause do
  @moduledoc """
  "Done for now": no unsolicited tag suggestions on any surface until the
  person's next local day. Opening the Builder or asking Qai still works.
  """

  import Ecto.Query

  alias Qlarius.Nudges.MeFileNudge
  alias Qlarius.Onboarding.SetupPause
  alias Qlarius.Repo

  @nudge_key "tagging_later"

  def pause_for_local_day(me_file_id, user, now \\ DateTime.utc_now()) do
    until = user |> SetupPause.local_day_end(now) |> DateTime.truncate(:second)
    now = DateTime.truncate(now, :second)

    Repo.insert!(
      %MeFileNudge{
        me_file_id: me_file_id,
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

    {:ok, until}
  end

  def resume(me_file_id) do
    from(n in MeFileNudge, where: n.me_file_id == ^me_file_id and n.nudge_key == @nudge_key)
    |> Repo.update_all(set: [dismissed_until: nil])

    :ok
  end

  @doc "True while tagging, or all setup, is put off for the day."
  def active?(me_file_id, now \\ DateTime.utc_now()) when is_integer(me_file_id) do
    tagging_paused?(me_file_id, now) or SetupPause.active?(me_file_id, now)
  end

  def tagging_paused?(me_file_id, now \\ DateTime.utc_now()) do
    Repo.exists?(
      from n in MeFileNudge,
        where:
          n.me_file_id == ^me_file_id and n.nudge_key == @nudge_key and n.dismissed_until > ^now
    )
  end
end
