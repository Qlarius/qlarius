defmodule Qlarius.Repo.Migrations.AddTraitTargetingPrerequisites do
  use Ecto.Migration

  def change do
    alter table(:traits) do
      add :prerequisite_for_targeting, :boolean, null: false, default: false
    end
  end
end
