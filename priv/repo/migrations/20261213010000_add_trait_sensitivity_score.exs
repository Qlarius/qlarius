defmodule Qlarius.Repo.Migrations.AddTraitSensitivityScore do
  use Ecto.Migration

  def change do
    alter table(:traits) do
      add :sensitivity_score, :integer, null: false, default: 0
    end

    create constraint(:traits, :traits_sensitivity_score_check,
             check:
               "sensitivity_score BETWEEN 0 AND 2 AND (parent_trait_id IS NULL OR sensitivity_score = 0)"
           )
  end
end
