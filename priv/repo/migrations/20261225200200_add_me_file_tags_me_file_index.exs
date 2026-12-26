defmodule Qlarius.Repo.Migrations.AddMeFileTagsMeFileIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:me_file_tags, [:me_file_id, :trait_id], concurrently: true)
  end
end
