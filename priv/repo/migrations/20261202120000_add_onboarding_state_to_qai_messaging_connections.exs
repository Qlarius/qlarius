defmodule Qlarius.Repo.Migrations.AddOnboardingStateToQaiMessagingConnections do
  use Ecto.Migration

  def change do
    alter table(:qai_messaging_connections) do
      add :onboarding_state, :map, default: %{}, null: false
    end
  end
end
