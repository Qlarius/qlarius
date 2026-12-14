defmodule Qlarius.Repo.Migrations.AddCoveringPendingThrottledOffersIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # Include campaign_id and media_piece_id so throttled activation can filter
    # live campaigns and join media_pieces/ad_categories via an index-only scan
    # on offers without heap fetches.
    create_if_not_exists index(:offers, [:me_file_id, :pending_until, :id],
                           include: [:campaign_id, :media_piece_id],
                           where: "is_current = false AND is_throttled = true",
                           concurrently: true,
                           name: :offers_pending_throttled_covering_index
                         )

    drop_if_exists index(:offers, [:me_file_id, :pending_until, :id],
                     concurrently: true,
                     name: :offers_pending_throttled_index
                   )
  end

  def down do
    create_if_not_exists index(:offers, [:me_file_id, :pending_until, :id],
                           where: "is_current = false AND is_throttled = true",
                           concurrently: true,
                           name: :offers_pending_throttled_index
                         )

    drop_if_exists index(:offers, [:me_file_id, :pending_until, :id],
                     concurrently: true,
                     name: :offers_pending_throttled_covering_index
                   )
  end
end
