defmodule Qlarius.Jobs.UpdateAgeTagsWorkerTest do
  use Qlarius.DataCase, async: false
  use Oban.Testing, repo: Qlarius.Repo

  import Ecto.Query

  alias Qlarius.Accounts
  alias Qlarius.Jobs.{SyncMeFileToTargetPopulationsWorker, UpdateAgeTagsWorker}
  alias Qlarius.Repo
  alias Qlarius.Timezones
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.MeFiles.{MeFile, MeFileTag}
  alias Qlarius.YouData.Traits.Trait

  setup do
    ensure_age_parent!()

    ages = Map.new(18..25, fn age -> {age, ensure_age_child!(age)} end)
    %{ages: ages}
  end

  defp ensure_age_parent! do
    case Repo.get(Trait, 93) do
      nil ->
        Repo.insert!(%Trait{
          id: 93,
          trait_name: "Age",
          display_order: 1,
          is_active: true,
          input_type: "single_select",
          added_by: 0,
          modified_by: 0
        })

      existing ->
        existing
    end
  end

  defp ensure_age_child!(age) do
    name = Integer.to_string(age)

    case Repo.get_by(Trait, parent_trait_id: 93, trait_name: name) do
      nil ->
        Repo.insert!(%Trait{
          trait_name: name,
          parent_trait_id: 93,
          display_order: age,
          is_active: true,
          input_type: "single_select",
          added_by: 0,
          modified_by: 0
        })

      existing ->
        existing
    end
  end

  defp create_user(opts \\ []) do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "owner-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1980-04-01]
      })

    case Keyword.get(opts, :timezone) do
      nil ->
        user

      timezone ->
        {:ok, user} = Accounts.update_user(user, %{timezone: timezone})
        user
    end
  end

  defp create_mefile_with_age_tag(dob, age_trait, opts \\ []) do
    attrs = %{
      alias: "bday-#{System.unique_integer([:positive])}",
      date_of_birth: dob
    }

    attrs =
      case Keyword.get(opts, :true_user_id) do
        nil -> attrs
        true_user_id -> Map.put(attrs, :true_user_id, true_user_id)
      end

    {:ok, %{user: user, me_file: me_file}} = Accounts.register_new_user(attrs)

    case Keyword.get(opts, :timezone) do
      nil ->
        :ok

      timezone ->
        {:ok, _} = Accounts.update_user(user, %{timezone: timezone})
    end

    if raw_timezone = Keyword.get(opts, :raw_timezone) do
      user
      |> Ecto.Changeset.change(%{timezone: raw_timezone})
      |> Repo.update!()
    end

    %MeFileTag{}
    |> MeFileTag.changeset(%{
      me_file_id: me_file.id,
      trait_id: age_trait.id,
      tag_value: age_trait.trait_name,
      added_by: user.id,
      modified_by: user.id
    })
    |> Repo.insert!()

    me_file
  end

  defp run_scheduled(utc_now) do
    perform_job(UpdateAgeTagsWorker, %{"scheduled" => true, "utc_now" => utc_now})
  end

  defp age_tag_value(me_file_id) do
    from(mt in MeFileTag,
      join: t in Trait,
      on: mt.trait_id == t.id,
      where: mt.me_file_id == ^me_file_id and t.parent_trait_id == 93,
      select: mt.tag_value
    )
    |> Repo.one()
  end

  test "scheduled run skips 07:05 UTC in PST (23:05 Pacific) and runs at 08:05 UTC (00:05 Pacific)",
       %{ages: ages} do
    # Jan 15 is PST (UTC-8):
    # - 2026-01-15T07:05:00Z is 2026-01-14 23:05 PST (the night BEFORE Jan 15!) -> must skip.
    # - 2026-01-15T08:05:00Z is 2026-01-15 00:05 PST -> must update Jan 15 birthdays to 21.
    me_file = create_mefile_with_age_tag(~D[2005-01-15], ages[20])

    assert :ok =
             perform_job(UpdateAgeTagsWorker, %{
               "scheduled" => true,
               "utc_now" => "2026-01-15T07:05:00Z"
             })

    assert age_tag_value(me_file.id) == "20"

    assert :ok =
             perform_job(UpdateAgeTagsWorker, %{
               "scheduled" => true,
               "utc_now" => "2026-01-15T08:05:00Z"
             })

    assert age_tag_value(me_file.id) == "21"
    assert_enqueued(worker: SyncMeFileToTargetPopulationsWorker, args: %{me_file_id: me_file.id})
  end

  test "scheduled run executes at 07:05 UTC in PDT (00:05 Pacific) and catches up missed days", %{
    ages: ages
  } do
    # July 15 is PDT (UTC-7): 2026-07-15T07:05:00Z is 2026-07-15 00:05 PDT.
    # Also seed a birthday 2 days earlier (July 13) whose tag was missed.
    today_mf = create_mefile_with_age_tag(~D[2005-07-15], ages[20])
    missed_mf = create_mefile_with_age_tag(~D[2005-07-13], ages[20])

    assert :ok =
             perform_job(UpdateAgeTagsWorker, %{
               "scheduled" => true,
               "utc_now" => "2026-07-15T07:05:00Z"
             })

    assert age_tag_value(today_mf.id) == "21"
    assert age_tag_value(missed_mf.id) == "21"

    # Re-running is idempotent (0 updates).
    assert {:ok, 0} =
             MeFiles.update_age_tags_for_birthdate(~D[2026-07-15], reference_date: ~D[2026-07-15])
  end

  test "updates Feb 29 birthdays on March 1 in non-leap years", %{ages: ages} do
    leap_mf = create_mefile_with_age_tag(~D[2004-02-29], ages[20])

    # 2025 is not a leap year: March 1 updates Feb 29 birthdays to 21.
    assert {:ok, updated} =
             MeFiles.update_age_tags_for_birthdate(~D[2025-03-01], reference_date: ~D[2025-03-01])

    assert updated >= 1
    assert age_tag_value(leap_mf.id) == "21"
    assert_enqueued(worker: SyncMeFileToTargetPopulationsWorker, args: %{me_file_id: leap_mf.id})
  end

  test "age tags flip just after each user's local birthday midnight", %{ages: ages} do
    eastern = create_mefile_with_age_tag(~D[2005-01-15], ages[20], timezone: "America/New_York")
    hawaii = create_mefile_with_age_tag(~D[2005-01-15], ages[20], timezone: "America/Honolulu")
    unset = create_mefile_with_age_tag(~D[2005-01-15], ages[20])

    unknown =
      create_mefile_with_age_tag(~D[2005-01-15], ages[20], raw_timezone: "Europe/London")

    # 23:05 EST Jan 14, 21:05 PST Jan 14, 19:05 HST Jan 14.
    assert :ok = run_scheduled("2026-01-15T04:05:00Z")
    assert age_tag_value(eastern.id) == "20"
    assert age_tag_value(hawaii.id) == "20"
    assert age_tag_value(unset.id) == "20"
    assert age_tag_value(unknown.id) == "20"

    # 00:05 EST. Pacific and Hawaii are still on Jan 14.
    assert :ok = run_scheduled("2026-01-15T05:05:00Z")
    assert age_tag_value(eastern.id) == "21"
    assert age_tag_value(hawaii.id) == "20"
    assert age_tag_value(unset.id) == "20"
    assert age_tag_value(unknown.id) == "20"

    # 00:05 PST, which is 22:05 HST on Jan 14. The old job flipped everyone here.
    assert :ok = run_scheduled("2026-01-15T08:05:00Z")
    assert age_tag_value(eastern.id) == "21"
    assert age_tag_value(unset.id) == "21"
    assert age_tag_value(unknown.id) == "21"
    assert age_tag_value(hawaii.id) == "20"

    # 00:05 HST.
    assert :ok = run_scheduled("2026-01-15T10:05:00Z")
    assert age_tag_value(hawaii.id) == "21"
  end

  test "Hawaii browser and stored IANA name both wait for Honolulu midnight", %{ages: ages} do
    detected = Timezones.detect_from_browser("Pacific/Honolulu")
    assert detected == "America/Honolulu"
    assert Qlarius.DateTime.to_timezone(~U[2026-01-15 05:05:00Z], detected).hour == 19

    browser = create_mefile_with_age_tag(~D[2005-01-15], ages[20], timezone: detected)

    stored =
      create_mefile_with_age_tag(~D[2005-01-15], ages[20], raw_timezone: "Pacific/Honolulu")

    for hour <- ["05", "08"] do
      assert :ok = run_scheduled("2026-01-15T#{hour}:05:00Z")
      assert age_tag_value(browser.id) == "20"
      assert age_tag_value(stored.id) == "20"
    end

    assert :ok = run_scheduled("2026-01-15T10:05:00Z")
    assert age_tag_value(browser.id) == "21"
    assert age_tag_value(stored.id) == "21"
  end

  test "a full page of correct tags does not hide a later stale birthday", %{ages: ages} do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    prefix = "batch-#{System.unique_integer([:positive])}"

    users =
      for n <- 1..500 do
        %{
          alias: "#{prefix}-#{n}",
          timezone: "America/New_York",
          inserted_at: now,
          updated_at: now
        }
      end

    {500, users} = Repo.insert_all(Accounts.User, users, returning: [:id])

    files =
      for user <- users do
        %{user_id: user.id, date_of_birth: ~D[2005-01-15], created_at: now, updated_at: now}
      end

    {500, files} = Repo.insert_all(MeFile, files, returning: [:id, :user_id])

    tags =
      for file <- files do
        %{
          me_file_id: file.id,
          trait_id: ages[21].id,
          tag_value: "21",
          added_by: file.user_id,
          modified_by: file.user_id,
          added_date: now,
          modified_date: now
        }
      end

    Repo.insert_all(MeFileTag, tags)
    stale = create_mefile_with_age_tag(~D[2005-01-15], ages[20], timezone: "America/New_York")

    assert :ok = run_scheduled("2026-01-15T05:05:00Z")
    assert age_tag_value(stale.id) == "21"
    assert_enqueued(worker: SyncMeFileToTargetPopulationsWorker, args: %{me_file_id: stale.id})

    refute_enqueued(
      worker: SyncMeFileToTargetPopulationsWorker,
      args: %{me_file_id: hd(files).id}
    )
  end

  test "catch-up repairs a missed eastern birthday and does not apply a future one", %{
    ages: ages
  } do
    missed = create_mefile_with_age_tag(~D[2005-01-13], ages[20], timezone: "America/New_York")
    future = create_mefile_with_age_tag(~D[2005-01-16], ages[20], timezone: "America/New_York")

    assert :ok = run_scheduled("2026-01-15T05:05:00Z")
    assert age_tag_value(missed.id) == "21"
    assert age_tag_value(future.id) == "20"
  end

  test "a proxy persona flips on the true user's midnight", %{ages: ages} do
    eastern = create_user(timezone: "America/New_York")
    hawaii = create_user(timezone: "America/Honolulu")

    persona =
      create_mefile_with_age_tag(~D[2005-01-15], ages[20],
        true_user_id: eastern.id,
        timezone: "America/Honolulu"
      )

    Repo.update_all(
      from(up in Qlarius.Accounts.UserProxy, where: up.proxy_user_id == ^persona.user_id),
      set: [active: true]
    )

    # Newer inactive link must not steal the clock from the active Eastern user.
    {:ok, _} = Accounts.create_proxy_user(hawaii.id, persona.user_id)

    own_hawaii =
      create_mefile_with_age_tag(~D[2005-01-15], ages[20], timezone: "America/Honolulu")

    assert :ok = run_scheduled("2026-01-15T04:05:00Z")
    assert age_tag_value(persona.id) == "20"

    # 00:05 EST, still the evening of Jan 14 in Hawaii.
    assert :ok = run_scheduled("2026-01-15T05:05:00Z")
    assert age_tag_value(persona.id) == "21"
    assert age_tag_value(own_hawaii.id) == "20"
  end

  test "a proxy persona whose true user has no zone uses Pacific", %{ages: ages} do
    true_user = create_user()

    persona =
      create_mefile_with_age_tag(~D[2005-01-15], ages[20],
        true_user_id: true_user.id,
        timezone: "America/Honolulu"
      )

    # 00:05 PST is 22:05 HST on Jan 14. Pacific flips; the persona's Hawaii zone would not.
    assert :ok = run_scheduled("2026-01-15T08:05:00Z")
    assert age_tag_value(persona.id) == "21"
  end

  test "eastern midnight follows the DST changeover", %{ages: ages} do
    spring = create_mefile_with_age_tag(~D[2005-03-08], ages[20], timezone: "America/New_York")

    # March 8 2026 springs forward at 02:00, so midnight is still EST (UTC-5).
    assert :ok = run_scheduled("2026-03-08T04:05:00Z")
    assert age_tag_value(spring.id) == "20"

    assert :ok = run_scheduled("2026-03-08T05:05:00Z")
    assert age_tag_value(spring.id) == "21"

    day_after = create_mefile_with_age_tag(~D[2005-03-09], ages[20], timezone: "America/New_York")

    # March 9 is EDT (UTC-4). 05:05 UTC is 01:05, not midnight.
    assert :ok = run_scheduled("2026-03-09T05:05:00Z")
    assert age_tag_value(day_after.id) == "20"

    assert :ok = run_scheduled("2026-03-09T04:05:00Z")
    assert age_tag_value(day_after.id) == "21"

    fall = create_mefile_with_age_tag(~D[2005-11-02], ages[20], timezone: "America/New_York")

    # Nov 1 2026 falls back at 02:00, so Nov 2 midnight is EST (UTC-5).
    assert :ok = run_scheduled("2026-11-02T04:05:00Z")
    assert age_tag_value(fall.id) == "20"

    assert :ok = run_scheduled("2026-11-02T05:05:00Z")
    assert age_tag_value(fall.id) == "21"
  end

  test "Arizona stays on standard time when Mountain is on daylight time", %{ages: ages} do
    denver = create_mefile_with_age_tag(~D[2005-07-15], ages[20], timezone: "America/Denver")
    arizona = create_mefile_with_age_tag(~D[2005-07-15], ages[20], timezone: "America/Phoenix")

    # 00:05 MDT, 23:05 MST the previous day.
    assert :ok = run_scheduled("2026-07-15T06:05:00Z")
    assert age_tag_value(denver.id) == "21"
    assert age_tag_value(arizona.id) == "20"

    assert :ok = run_scheduled("2026-07-15T07:05:00Z")
    assert age_tag_value(arizona.id) == "21"
  end

  test "zones that share an offset flip together", %{ages: ages} do
    eastern = create_mefile_with_age_tag(~D[2005-07-15], ages[20], timezone: "America/New_York")

    puerto_rico =
      create_mefile_with_age_tag(~D[2005-07-15], ages[20], timezone: "America/Puerto_Rico")

    central = create_mefile_with_age_tag(~D[2005-07-15], ages[20], timezone: "America/Chicago")

    assert :ok = run_scheduled("2026-07-15T04:05:00Z")
    assert age_tag_value(eastern.id) == "21"
    assert age_tag_value(puerto_rico.id) == "21"
    assert age_tag_value(central.id) == "20"
  end

  test "date and range args still update every MeFile for a manual backfill", %{ages: ages} do
    by_date = create_mefile_with_age_tag(~D[2005-06-01], ages[20], timezone: "America/Honolulu")

    assert :ok = perform_job(UpdateAgeTagsWorker, %{"date" => "2026-06-01"})
    assert age_tag_value(by_date.id) == "21"

    by_range = create_mefile_with_age_tag(~D[2005-06-02], ages[20], timezone: "America/Honolulu")

    assert :ok =
             perform_job(UpdateAgeTagsWorker, %{
               "start_date" => "2026-06-02",
               "end_date" => "2026-06-02"
             })

    assert age_tag_value(by_range.id) == "21"
  end
end
