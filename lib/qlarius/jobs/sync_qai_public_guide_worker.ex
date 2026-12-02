defmodule Qlarius.Jobs.SyncQaiPublicGuideWorker do
  @moduledoc """
  Daily Oban worker that checks `QAI_PUBLIC_GUIDES_URL` for updated public
  consumer guide content and digests changes into `qai_guides` for Qai.

  Missing, blank, 404, or unreachable URLs are silently ignored (returns `:ok`)
  so the job stays quiet until the public `qadabra.co` doc is live.
  """

  use Oban.Worker, queue: :default, max_attempts: 2

  alias Qlarius.Qai.Guides.Syncer

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    force? = Map.get(args, "force", false) == true

    case Syncer.sync_from_public_url(force: force?) do
      {:ok, _} -> :ok
      {:ok, _, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
