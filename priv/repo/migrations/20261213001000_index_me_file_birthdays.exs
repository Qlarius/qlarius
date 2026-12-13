defmodule Qlarius.Repo.Migrations.IndexMeFileBirthdays do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(
             :me_files,
             [
               "(EXTRACT(MONTH FROM date_of_birth)::integer)",
               "(EXTRACT(DAY FROM date_of_birth)::integer)",
               :id
             ],
             name: :me_files_birthday_id_index,
             concurrently: true
           )
  end
end
