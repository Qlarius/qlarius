defmodule Qlarius.Repo.Migrations.CreateUserAcknowledgements do
  use Ecto.Migration

  def change do
    create table(:user_acknowledgements) do
      add :user_id, references(:users), null: false
      add :me_file_id, references(:me_files), null: false
      add :kind, :string, null: false
      add :version, :string, null: false
      add :privacy_policy_version, :string
      add :terms_version, :string
      add :screen, :string, null: false
      add :ip, :string
      add :user_agent, :text
      add :acknowledged_at, :utc_datetime_usec, null: false
    end

    create unique_index(:user_acknowledgements, [:me_file_id, :kind, :version])
    create index(:user_acknowledgements, [:user_id, :kind])

    create constraint(:user_acknowledgements, :acknowledgement_versions,
             check: """
             (kind = 'terms_agreed' AND privacy_policy_version IS NOT NULL AND terms_version IS NOT NULL)
             OR (kind = 'sensitivity_notice_seen' AND privacy_policy_version IS NULL AND terms_version IS NULL)
             """
           )

    execute(
      """
      CREATE FUNCTION keep_user_acknowledgement() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'user_acknowledgements is append-only';
      END;
      $$ LANGUAGE plpgsql
      """,
      "DROP FUNCTION keep_user_acknowledgement()"
    )

    execute(
      """
      CREATE TRIGGER keep_user_acknowledgement BEFORE UPDATE OR DELETE ON user_acknowledgements
      FOR EACH ROW EXECUTE FUNCTION keep_user_acknowledgement()
      """,
      "DROP TRIGGER keep_user_acknowledgement ON user_acknowledgements"
    )
  end
end
