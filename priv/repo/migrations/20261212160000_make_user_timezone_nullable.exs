defmodule Qlarius.Repo.Migrations.MakeUserTimezoneNullable do
  use Ecto.Migration

  # users.timezone was added with default "America/New_York", so a stored
  # Eastern zone cannot be told apart from "never chose". Age tags need that
  # distinction: unset means Pacific, and treating the default as Eastern
  # would move tags earlier for anyone west of Eastern who never picked a zone.
  #
  # Clears only that default. Any other IANA name was written by an explicit
  # choice or by browser detection and is left alone. Rollback puts NULL back
  # to America/New_York and restores the default, which merges the two cases
  # again (including accounts created with no zone after this migration).

  def up do
    alter table(:users) do
      modify :timezone, :string, null: true, default: nil
    end

    execute "UPDATE users SET timezone = NULL WHERE timezone = 'America/New_York'"
  end

  def down do
    execute "UPDATE users SET timezone = 'America/New_York' WHERE timezone IS NULL"

    alter table(:users) do
      modify :timezone, :string, null: true, default: "America/New_York"
    end
  end
end
