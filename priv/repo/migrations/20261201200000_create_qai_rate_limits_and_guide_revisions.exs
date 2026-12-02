defmodule Qlarius.Repo.Migrations.CreateQaiRateLimitsAndGuideRevisions do
  use Ecto.Migration

  def change do
    create table(:qai_rate_limit_buckets) do
      add :bucket_key, :string, null: false
      add :count, :integer, null: false, default: 0
      add :window_ends_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:qai_rate_limit_buckets, [:bucket_key])
    create index(:qai_rate_limit_buckets, [:window_ends_at])

    create table(:qai_guide_revisions) do
      add :qai_guide_id, references(:qai_guides, on_delete: :nilify_all)
      add :slug, :string, null: false
      add :action, :string, null: false
      add :actor_type, :string, null: false, default: "system"
      add :actor_user_id, :bigint
      add :changed_fields, {:array, :string}, null: false, default: []
      add :previous_snapshot, :map
      add :new_snapshot, :map
      add :inserted_at, :utc_datetime, null: false
    end

    create index(:qai_guide_revisions, [:qai_guide_id, :inserted_at])
    create index(:qai_guide_revisions, [:slug, :inserted_at])
  end
end
