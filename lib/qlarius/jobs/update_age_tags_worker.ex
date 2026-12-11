defmodule Qlarius.Jobs.UpdateAgeTagsWorker do
  @moduledoc """
  Updates MeFile age tags (Trait parent 93) after midnight Pacific time
  (`America/Los_Angeles`) so an age tag never flips before a user's birthday in
  any mainland US time zone.

  Because `Oban.Plugins.Cron` runs in UTC, the cron entry fires at both `07:05`
  and `08:05` UTC with `args: %{"scheduled" => true}` and this worker executes
  only during hour `0` in `America/Los_Angeles` (00:05 PDT in summer, 00:05 PST
  in winter), automatically tracking DST.

  Scheduled runs sweep the past 7 Pacific dates so any missed day catches up
  automatically; `MeFiles.update_age_tags_for_birthdate/2` skips MeFiles whose
  age tag already matches their current age.
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  alias Qlarius.YouData.MeFiles

  @pacific_tz "America/Los_Angeles"
  @catchup_days 6

  def pacific_timezone, do: @pacific_tz

  def pacific_now(utc_now \\ DateTime.utc_now()) do
    DateTime.shift_zone!(utc_now, @pacific_tz)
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

    Enum.each(Date.range(start_date, end_date), fn date ->
      MeFiles.update_age_tags_for_birthdate(date, reference_date: end_date)
    end)

    :ok
  end

  def perform(%Oban.Job{args: %{"scheduled" => true} = args}) do
    utc_now =
      case Map.get(args, "utc_now") do
        iso when is_binary(iso) ->
          {:ok, dt, _offset} = DateTime.from_iso8601(iso)
          dt

        _ ->
          DateTime.utc_now()
      end

    now = pacific_now(utc_now)

    if now.hour == 0 do
      today = DateTime.to_date(now)
      start_date = Date.add(today, -@catchup_days)

      Enum.each(Date.range(start_date, today), fn date ->
        MeFiles.update_age_tags_for_birthdate(date, reference_date: today)
      end)
    end

    :ok
  end

  def perform(_job) do
    today = pacific_today()
    MeFiles.update_age_tags_for_birthdate(today, reference_date: today)
    :ok
  end
end
