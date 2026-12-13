defmodule Qlarius.Onboarding.SetupInvite do
  @moduledoc false

  import Ecto.Query

  alias Qlarius.Nudges.MeFileNudge
  alias Qlarius.Onboarding.SetupPause
  alias Qlarius.Qai.Onboarding
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile

  @nudge_key "content_setup_invite"
  @skipped_key "content_welcome_skipped_setup"

  def mark_skipped_setup(me_file_id) when is_integer(me_file_id) do
    upsert_nudge(me_file_id, @skipped_key, dismissed_until: nil)
    :ok
  end

  def mark_skipped_setup(_), do: :ok

  def skipped_setup?(me_file_id) when is_integer(me_file_id) do
    Repo.exists?(
      from n in MeFileNudge,
        where: n.me_file_id == ^me_file_id and n.nudge_key == ^@skipped_key
    )
  end

  def skipped_setup?(_), do: false

  def show?(me_file, user \\ nil)

  def show?(%MeFile{id: id} = me_file, _user) when is_integer(id) do
    skipped_setup?(id) and
      not SetupPause.active?(id) and
      not invite_dismissed?(id) and
      setup_still_open?(me_file)
  rescue
    _ -> false
  end

  def show?(_, _), do: false

  def defer(me_file, user) do
    SetupPause.defer_for_local_day(me_file, user)
  end

  def dismiss(me_file_id) when is_integer(me_file_id) do
    until =
      DateTime.utc_now() |> DateTime.add(7 * 24 * 60 * 60, :second) |> DateTime.truncate(:second)

    upsert_nudge(me_file_id, @nudge_key, dismissed_until: until)
    :ok
  end

  def dismiss(_), do: :ok

  defp invite_dismissed?(me_file_id) do
    now = DateTime.utc_now()

    case Repo.one(
           from n in MeFileNudge,
             where: n.me_file_id == ^me_file_id and n.nudge_key == ^@nudge_key,
             select: n.dismissed_until
         ) do
      %DateTime{} = until -> DateTime.compare(until, now) == :gt
      _ -> false
    end
  end

  defp setup_still_open?(%MeFile{id: id}) when is_integer(id) do
    progress = Onboarding.essentials_progress(id)

    cond do
      is_integer(progress.survey_id) and progress.complete? == false -> true
      is_integer(progress.survey_id) and progress.complete? == true -> false
      true -> true
    end
  rescue
    _ -> true
  end

  defp setup_still_open?(_), do: true

  defp upsert_nudge(me_file_id, key, opts) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    until = Keyword.get(opts, :dismissed_until)

    Repo.insert!(
      %MeFileNudge{
        me_file_id: me_file_id,
        nudge_key: key,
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
  end
end
