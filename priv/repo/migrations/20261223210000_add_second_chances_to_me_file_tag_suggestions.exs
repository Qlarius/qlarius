defmodule Qlarius.Repo.Migrations.AddSecondChancesToMeFileTagSuggestions do
  use Ecto.Migration

  def up do
    alter table(:me_file_tag_suggestions) do
      add :returned_at, :utc_datetime
      add :declined_for_good, :boolean, null: false, default: false
    end

    flush()

    # A no given to Qai was asked for in words, so it stays a no.
    execute("""
    UPDATE me_file_tag_suggestions
    SET declined_for_good = true
    WHERE not_interested_at IS NOT NULL AND last_channel = 'qai'
    """)
  end

  def down do
    alter table(:me_file_tag_suggestions) do
      remove :returned_at
      remove :declined_for_good
    end
  end
end
