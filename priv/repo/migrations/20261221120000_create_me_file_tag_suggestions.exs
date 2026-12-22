defmodule Qlarius.Repo.Migrations.CreateMeFileTagSuggestions do
  use Ecto.Migration

  def change do
    create table(:me_file_tag_suggestions) do
      add :me_file_id, references(:me_files, on_delete: :delete_all), null: false
      add :trait_id, references(:traits, on_delete: :delete_all), null: false
      add :shown_count, :integer, null: false, default: 0
      add :last_shown_at, :utc_datetime
      add :last_channel, :text
      add :snooze_count, :integer, null: false, default: 0
      add :snoozed_until, :utc_datetime
      add :not_interested_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:me_file_tag_suggestions, [:me_file_id, :trait_id])
    create index(:me_file_tag_suggestions, [:trait_id])
  end
end
