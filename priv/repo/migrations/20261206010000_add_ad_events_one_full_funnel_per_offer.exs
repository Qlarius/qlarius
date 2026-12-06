defmodule Qlarius.Repo.Migrations.AddAdEventsOneFullFunnelPerOffer do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # Existing accidental duplicate full_funnel rows would block a unique index.
    # Keep every AdEvent (and its ledger entries); only clear completion_kind on
    # later duplicates so reporting/uniqueness treat the earliest as the funnel.
    execute("""
    WITH ranked AS (
      SELECT
        id,
        ROW_NUMBER() OVER (PARTITION BY offer_id ORDER BY id ASC) AS rn
      FROM ad_events
      WHERE completion_kind = 'full_funnel'
    )
    UPDATE ad_events AS ae
    SET completion_kind = NULL
    FROM ranked
    WHERE ae.id = ranked.id
      AND ranked.rn > 1
    """)

    create unique_index(:ad_events, [:offer_id],
             where: "completion_kind = 'full_funnel'",
             name: :ad_events_one_full_funnel_per_offer_idx,
             concurrently: true
           )
  end

  def down do
    drop_if_exists index(:ad_events, [:offer_id],
                     name: :ad_events_one_full_funnel_per_offer_idx,
                     concurrently: true
                   )
  end
end
