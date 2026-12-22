defmodule Qlarius.Repo.Migrations.CreateTraitCategoryArtworks do
  use Ecto.Migration

  def change do
    create table(:trait_category_artworks) do
      add :trait_category_id, references(:trait_categories, on_delete: :delete_all), null: false
      add :theme, :text, null: false
      add :content_type, :text, null: false
      add :width, :integer, null: false
      add :height, :integer, null: false
      add :byte_size, :integer, null: false
      add :version, :text, null: false
      add :data, :binary, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:trait_category_artworks, [:trait_category_id, :theme])
  end
end
