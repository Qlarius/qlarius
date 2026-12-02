defmodule Qlarius.Jobs.SweepExpiredQaiSessionsWorker do
  @moduledoc """
  Hard-deletes expired web Qai sessions, prunes rolled-off messages from
  Messages-channel Qai threads according to each user's fleeting preferences,
  purges expired inbound Qai Oban job records, and prunes expired rate-limit
  buckets.
  """

  use Oban.Worker, queue: :maintenance, max_attempts: 3

  require Logger

  alias Qlarius.Accounts
  alias Qlarius.Qai.{RateLimiter, Sessions}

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

    case Sessions.purge_expired_inbound_oban_jobs() do
      0 ->
        :ok

      count ->
        Logger.info("SweepExpiredQaiSessionsWorker: purged #{count} old Qai inbound Oban jobs")
    end

    _ = RateLimiter.prune_expired()
    _ = Accounts.prune_expired_qai_signin_tokens()

    :ok
  end
end
