defmodule Qlarius.Repo.Migrations.AddNextActivationCheckAtToMeFiles do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute("""
    ALTER TABLE me_files
      ADD COLUMN IF NOT EXISTS next_activation_check_at timestamp without time zone
    """)

    create_if_not_exists index(:me_files, [:next_activation_check_at, :id],
                           where: "next_activation_check_at IS NOT NULL",
                           concurrently: true,
                           name: :me_files_next_activation_check_at_index
                         )
  end

  def down do
    drop_if_exists index(:me_files, [:next_activation_check_at, :id],
                     concurrently: true,
                     name: :me_files_next_activation_check_at_index
                   )

    execute("""
    ALTER TABLE me_files
      DROP COLUMN IF EXISTS next_activation_check_at
    """)
  end
end
