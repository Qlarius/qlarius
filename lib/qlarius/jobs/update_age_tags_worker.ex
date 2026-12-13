defmodule Qlarius.Jobs.UpdateAgeTagsWorker do
  @moduledoc """
  Updates MeFile age tags (Trait parent 93) just after midnight in the time
  zone that owns the MeFile.

  The clock is the true user's `users.timezone` when the MeFile belongs to a
  proxy persona, and the MeFile user's own zone otherwise. Nil and unknown
  zones use Pacific (`America/Los_Angeles`). Notification workers are
  unchanged: they still read a stored zone and fall back to Eastern.

  Oban cron runs in UTC, so this job is scheduled every hour at minute 5. A
  run updates only the zones whose local hour is 0, which follows DST, and
  sweeps that local date plus the previous 6 days.
  `MeFiles.update_age_tags_for_birthdates/2` skips a tag that already matches,
  so a missed hour or day is repaired on a later midnight and a tag never
  moves to the older age before that local birthday.

  `%{"date" => "YYYY-MM-DD"}` and
  `%{"start_date" => ..., "end_date" => ...}` still update every matching
  MeFile for a manual backfill and do not consult the clock. A job with no
  args does the same hour-0 sweep as the cron, at the current time.
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  alias Qlarius.Timezones
  alias Qlarius.YouData.MeFiles

  @catchup_days 6

  def pacific_timezone, do: Timezones.pacific()

  def pacific_now(utc_now \\ DateTime.utc_now()) do
    DateTime.shift_zone!(utc_now, Timezones.clock_zone(Timezones.pacific()))
  end

  def pacific_today(utc_now \\ DateTime.utc_now()) do
    utc_now |> pacific_now() |> DateTime.to_date()
  end

  @impl true
  def perform(%Oban.Job{args: %{"date" => date_string}}) do
    date = Date.from_iso8601!(date_string)
    MeFiles.update_age_tags_for_birthdate(date, reference_date: date)
    :ok
  end

  def perform(%Oban.Job{
        args: %{"start_date" => start_date_string, "end_date" => end_date_string}
      }) do
    start_date = Date.from_iso8601!(start_date_string)
    end_date = Date.from_iso8601!(end_date_string)

    MeFiles.update_age_tags_for_birthdates(Date.range(start_date, end_date))
    :ok
  end

  def perform(%Oban.Job{} = job) do
    sweep_local_midnights(utc_now_from_args(job.args))
    :ok
  end

  defp sweep_local_midnights(utc_now) do
    midnights =
      for zone <- Timezones.age_tag_zones(),
          local = DateTime.shift_zone!(utc_now, Timezones.clock_zone(zone)),
          local.hour == 0,
          do: {DateTime.to_date(local), zone}

    midnights
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.each(fn {today, zones} ->
      dates = Date.range(Date.add(today, -@catchup_days), today)
      MeFiles.update_age_tags_for_birthdates(dates, zones: zones)
    end)
  end

  defp utc_now_from_args(args) do
    case Map.get(args, "utc_now") do
      iso when is_binary(iso) ->
        {:ok, utc_now, _offset} = DateTime.from_iso8601(iso)
        utc_now

      _ ->
        DateTime.utc_now()
    end
  end
end
