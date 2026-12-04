defmodule Qlarius.Repo.Migrations.DefaultTagDisplayModeToTag do
  use Ecto.Migration

  # New MeFiles open in tag view. Rows already stored as list stay there;
  # that value is a saved choice (or the previous default applied to
  # existing files).
  def up do
    alter table(:me_files) do
      modify :tag_display_mode, :string, null: false, default: "tag"
    end
  end

  def down do
    alter table(:me_files) do
      modify :tag_display_mode, :string, null: false, default: "list"
    end
  end
end
