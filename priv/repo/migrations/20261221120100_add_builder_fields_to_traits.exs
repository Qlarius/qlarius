defmodule Qlarius.Repo.Migrations.AddBuilderFieldsToTraits do
  use Ecto.Migration

  def change do
    alter table(:traits) do
      add :builder_headline, :text
      add :builder_description, :text
      add :builder_enabled, :boolean, null: false, default: true
    end
  end
end
