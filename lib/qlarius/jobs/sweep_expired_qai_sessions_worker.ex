defmodule Qlarius.Jobs.SweepExpiredQaiSessionsWorker do
  @moduledoc """
  Hard-deletes expired web Qai sessions and prunes rolled-off messages from
  Messages-channel Qai threads according to each user's fleeting preferences.
  """

  use Oban.Worker, queue: :maintenance, max_attempts: 3

  require Logger

  alias Qlarius.Qai.Sessions

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    case Sessions.sweep_expired() do
      0 -> :ok
      count -> Logger.info("SweepExpiredQaiSessionsWorker: deleted #{count} expired sessions")
    end

    case Sessions.prune_expired_messages_channel() do
      0 ->
        :ok

      count ->
        Logger.info("SweepExpiredQaiSessionsWorker: pruned #{count} expired Qai Messages turns")
    end

    :ok
  end
end
