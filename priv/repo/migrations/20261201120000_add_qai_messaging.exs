defmodule Qlarius.Repo.Migrations.AddQaiMessaging do
  use Ecto.Migration

  def up do
    create table(:qai_messaging_connections) do
      add :me_file_id, references(:me_files, on_delete: :delete_all), null: false
      add :provider, :text, null: false, default: "sendblue"
      add :status, :text, null: false, default: "active"
      add :connected_at, :utc_datetime
      add :vcard_sent_at, :utc_datetime
      add :last_inbound_at, :utc_datetime
      add :last_outbound_at, :utc_datetime
      add :consecutive_unanswered_alerts, :integer, null: false, default: 0
      add :backoff_until, :utc_datetime
      add :paused_until, :utc_datetime
      add :pending_tag_proposal, :map

      timestamps(type: :utc_datetime)
    end

    create unique_index(:qai_messaging_connections, [:me_file_id])
    create index(:qai_messaging_connections, [:status, :backoff_until])

    alter table(:me_files) do
      add :qai_chat_fleet_after_hours, :integer, null: false, default: 24
      add :qai_messages_fleet_after_days, :integer, null: false, default: 14
    end

    alter table(:qai_sessions) do
      add :channel, :text, null: false, default: "web"
    end

    create index(:qai_sessions, [:me_file_id, :channel])

    alter table(:qai_messages) do
      add :external_id, :text
      add :delivery_status, :text
      add :metadata, :map, null: false, default: %{}
    end

    create unique_index(:qai_messages, [:external_id], where: "external_id IS NOT NULL")

    # Move consumer notification preferences from user-level to me_file-level so
    # each consumer MeFile (including proxy users) owns its own Qai + push settings.
    alter table(:notification_preferences) do
      add :me_file_id, references(:me_files, on_delete: :delete_all)
    end

    flush()

    execute """
    UPDATE notification_preferences np
    SET me_file_id = mf.id
    FROM (
      SELECT DISTINCT ON (user_id) id, user_id
      FROM me_files
      WHERE user_id IS NOT NULL
      ORDER BY user_id, id ASC
    ) mf
    WHERE mf.user_id = np.user_id
    """

    execute """
    DELETE FROM notification_preferences
    WHERE me_file_id IS NULL
    """

    drop index(:notification_preferences, [:user_id, :channel, :category])

    alter table(:notification_preferences) do
      modify :me_file_id, :bigint, null: false
      remove :user_id
    end

    create unique_index(:notification_preferences, [:me_file_id, :channel, :category])

    alter table(:notification_logs) do
      add :me_file_id, references(:me_files, on_delete: :nilify_all)
    end

    create index(:notification_logs, [:me_file_id])
  end

  def down do
    drop index(:notification_logs, [:me_file_id])

    alter table(:notification_logs) do
      remove :me_file_id
    end

    drop index(:notification_preferences, [:me_file_id, :channel, :category])

    alter table(:notification_preferences) do
      add :user_id, references(:users, on_delete: :delete_all)
    end

    flush()

    execute """
    UPDATE notification_preferences np
    SET user_id = mf.user_id
    FROM me_files mf
    WHERE mf.id = np.me_file_id
    """

    # Deduplicate if multiple MeFiles belonged to the same user before re-adding
    # the unique (user_id, channel, category) index.
    execute """
    DELETE FROM notification_preferences a
    USING notification_preferences b
    WHERE a.id > b.id
      AND a.user_id = b.user_id
      AND a.channel = b.channel
      AND a.category = b.category
    """

    execute """
    DELETE FROM notification_preferences
    WHERE user_id IS NULL
    """

    alter table(:notification_preferences) do
      modify :user_id, :bigint, null: false
      remove :me_file_id
    end

    create unique_index(:notification_preferences, [:user_id, :channel, :category])

    drop index(:qai_messages, [:external_id])

    alter table(:qai_messages) do
      remove :metadata
      remove :delivery_status
      remove :external_id
    end

    drop index(:qai_sessions, [:me_file_id, :channel])

    alter table(:qai_sessions) do
      remove :channel
    end

    alter table(:me_files) do
      remove :qai_messages_fleet_after_days
      remove :qai_chat_fleet_after_hours
    end

    drop index(:qai_messaging_connections, [:status, :backoff_until])
    drop index(:qai_messaging_connections, [:me_file_id])
    drop table(:qai_messaging_connections)
  end
end
