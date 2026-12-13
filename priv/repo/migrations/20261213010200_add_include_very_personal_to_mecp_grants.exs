defmodule Qlarius.Repo.Migrations.AddIncludeVeryPersonalToMecpGrants do
  use Ecto.Migration

  def change do
    alter table(:mecp_grants) do
      add :include_very_personal, :boolean, null: false, default: false
    end
  end
end
