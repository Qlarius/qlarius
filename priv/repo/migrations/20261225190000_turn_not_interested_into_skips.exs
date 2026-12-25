defmodule Qlarius.Repo.Migrations.TurnNotInterestedIntoSkips do
  use Ecto.Migration

  # Not interested on a Builder card is now a Skip, so earlier ones become the
  # skip answer, dated when they were made. One told to Qai is left alone: Qai
  # never saves an answer. The sync job is what a normal save would queue.
  def up do
    execute("""
    WITH converted AS (
      INSERT INTO me_file_tags
        (me_file_id, trait_id, tag_value, added_by, modified_by, added_date, modified_date)
      SELECT s.me_file_id, skip.id, skip.trait_name, COALESCE(m.user_id, 0),
             COALESCE(m.user_id, 0), s.not_interested_at, s.not_interested_at
      FROM me_file_tag_suggestions s
      JOIN me_files m ON m.id = s.me_file_id
      JOIN traits p ON p.id = s.trait_id AND NOT p.skip_exempt
      JOIN LATERAL (
        SELECT c.id, c.trait_name
        FROM traits c
        WHERE c.parent_trait_id = p.id AND c.is_active AND c.is_skipped_tag
        ORDER BY c.id
        LIMIT 1
      ) skip ON true
      WHERE s.not_interested_at IS NOT NULL
        AND s.last_channel IS DISTINCT FROM 'qai'
        AND NOT EXISTS (
          SELECT 1
          FROM me_file_tags mt
          JOIN traits t ON t.id = mt.trait_id
          WHERE mt.me_file_id = s.me_file_id AND COALESCE(t.parent_trait_id, t.id) = p.id
        )
      RETURNING me_file_id
    )
    INSERT INTO oban_jobs (worker, queue, args, max_attempts)
    SELECT DISTINCT 'Qlarius.Jobs.SyncMeFileToTargetPopulationsWorker', 'targets',
           jsonb_build_object('me_file_id', me_file_id), 3
    FROM converted
    """)

    execute("""
    UPDATE me_file_tag_suggestions s
    SET not_interested_at = NULL
    WHERE s.not_interested_at IS NOT NULL
      AND s.last_channel IS DISTINCT FROM 'qai'
      AND EXISTS (
        SELECT 1
        FROM me_file_tags mt
        JOIN traits t ON t.id = mt.trait_id
        WHERE mt.me_file_id = s.me_file_id AND COALESCE(t.parent_trait_id, t.id) = s.trait_id
      )
    """)
  end

  def down, do: :ok
end
