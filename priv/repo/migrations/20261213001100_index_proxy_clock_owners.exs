defmodule Qlarius.Repo.Migrations.IndexProxyClockOwners do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:user_proxies, [:proxy_user_id, "active DESC NULLS LAST", "id DESC"],
             name: :user_proxies_clock_owner_index,
             include: [:true_user_id],
             concurrently: true
           )
  end
end
