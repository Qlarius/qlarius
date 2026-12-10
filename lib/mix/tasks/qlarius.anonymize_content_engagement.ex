defmodule Mix.Tasks.Qlarius.AnonymizeContentEngagement do
  @moduledoc """
  Nulls me_file_id, session_id, and matching_tags_snapshot on all
  content_engagement_events rows.

  Dry run by default. Pass --confirm to write.

  In production (Gigalixir release, no Mix), call the maintenance module
  from a remote console instead:

      Qlarius.Maintenance.AnonymizeContentEngagementEvents.run(dry_run: true)
      Qlarius.Maintenance.AnonymizeContentEngagementEvents.run(dry_run: false)
  """
  use Mix.Task

  alias Qlarius.Maintenance.AnonymizeContentEngagementEvents

  @shortdoc "Null identifying fields on content_engagement_events (dry run default)"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest, invalid} = OptionParser.parse(args, strict: [confirm: :boolean])

    if invalid != [] do
      Mix.raise("Invalid options: #{inspect(invalid)}")
    end

    dry_run? = opts[:confirm] != true

    case AnonymizeContentEngagementEvents.run(dry_run: dry_run?) do
      {:ok, _} -> :ok
      other -> Mix.raise("Unexpected result: #{inspect(other)}")
    end
  end
end
