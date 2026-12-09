defmodule Qlarius.Maintenance.AnonymizeContentEngagementEvents do
  @moduledoc """
  One-off cleanup: nulls `me_file_id`, `session_id`, and
  `matching_tags_snapshot` on every `content_engagement_events` row.

  Not a migration. Run on purpose after deploy (Gigalixir has no Mix).

  ## Dry run (reports counts only)

      Qlarius.Maintenance.AnonymizeContentEngagementEvents.run(dry_run: true)

  ## Real run

      Qlarius.Maintenance.AnonymizeContentEngagementEvents.run(dry_run: false)

  Local Mix wrapper:

      mix qlarius.anonymize_content_engagement
      mix qlarius.anonymize_content_engagement --confirm
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.Tiqit.ContentEngagementEvent

  @doc """
  Counts rows that still hold any identifying reader field.
  """
  def counts do
    %{
      with_me_file_id:
        from(e in ContentEngagementEvent, where: not is_nil(e.me_file_id), select: count(e.id))
        |> Repo.one(),
      with_session_id:
        from(e in ContentEngagementEvent, where: not is_nil(e.session_id), select: count(e.id))
        |> Repo.one(),
      with_matching_tags_snapshot:
        from(e in ContentEngagementEvent,
          where: not is_nil(e.matching_tags_snapshot),
          select: count(e.id)
        )
        |> Repo.one(),
      with_any_identifying:
        from(e in ContentEngagementEvent,
          where:
            not is_nil(e.me_file_id) or not is_nil(e.session_id) or
              not is_nil(e.matching_tags_snapshot),
          select: count(e.id)
        )
        |> Repo.one()
    }
  end

  @doc """
  Nulls identifying reader fields on all engagement events.

  Options:
  - `:dry_run` (default `true`) — report counts only
  - `:io` — IO device for progress (default `:stdio`)
  """
  def run(opts \\ []) do
    dry_run? = Keyword.get(opts, :dry_run, true)
    io = Keyword.get(opts, :io, :stdio)
    before = counts()

    IO.puts(io, "=== Anonymize content_engagement_events ===")
    IO.puts(io, "Rows with me_file_id: #{before.with_me_file_id}")
    IO.puts(io, "Rows with session_id: #{before.with_session_id}")
    IO.puts(io, "Rows with matching_tags_snapshot: #{before.with_matching_tags_snapshot}")
    IO.puts(io, "Rows with any identifying field: #{before.with_any_identifying}")

    if dry_run? do
      IO.puts(io, "Dry run only. Pass dry_run: false (or --confirm via Mix) to update.")
      {:ok, %{mode: :dry_run, counts: before, updated: 0}}
    else
      {updated, _} =
        from(e in ContentEngagementEvent,
          where:
            not is_nil(e.me_file_id) or not is_nil(e.session_id) or
              not is_nil(e.matching_tags_snapshot)
        )
        |> Repo.update_all(set: [me_file_id: nil, session_id: nil, matching_tags_snapshot: nil])

      after_counts = counts()

      IO.puts(io, "Updated rows: #{updated}")
      IO.puts(io, "Rows with any identifying field after: #{after_counts.with_any_identifying}")

      {:ok, %{mode: :updated, counts: before, updated: updated, after: after_counts}}
    end
  end
end
