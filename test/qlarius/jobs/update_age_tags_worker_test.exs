defmodule Qlarius.Jobs.UpdateAgeTagsWorkerTest do
  use Qlarius.DataCase, async: true
  use Oban.Testing, repo: Qlarius.Repo

  import Ecto.Query

  alias Qlarius.Accounts
  alias Qlarius.Jobs.{SyncMeFileToTargetPopulationsWorker, UpdateAgeTagsWorker}
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.MeFiles.MeFileTag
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

  defp create_mefile_with_age_tag(dob, age_trait) do
    {:ok, %{user: user, me_file: me_file}} =
      Accounts.register_new_user(%{
        alias: "bday-#{System.unique_integer([:positive])}",
        date_of_birth: dob
      })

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
    assert {:ok, 0} = MeFiles.update_age_tags_for_birthdate(~D[2026-07-15], reference_date: ~D[2026-07-15])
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
end
