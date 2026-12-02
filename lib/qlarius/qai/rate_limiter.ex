defmodule Qlarius.Qai.RateLimiter do
  @moduledoc """
  Database-backed, deploy-safe, multi-node rate limiter for every Qai AI entry
  point (Web Qai, in-app Qai Messages, and SMS/iMessage inbound webhook).

  Uses a single atomic PostgreSQL upsert per bucket (`qai_rate_limit_buckets`)
  so limits survive restarts and are shared across all machines without extra
  infrastructure.
  """

  import Ecto.Query
  require Logger

  alias Qlarius.Qai.Messaging
  alias Qlarius.Repo

  @default_burst_per_minute 8
  @default_web_daily_limit 60

  @doc """
  Checks both per-minute burst and per-day limits for `me_file_id` on `surface`
  (`:messages` or `:web`).

  Returns `:ok` or `{:error, :burst_limit | :daily_limit}`.
  """
  def check_turn(me_file_id, surface \\ :messages, now \\ nil)
      when is_integer(me_file_id) and surface in [:messages, :web] do
    now = (now || DateTime.utc_now()) |> DateTime.truncate(:second)
    burst_limit = burst_limit_per_minute()
    daily_limit = daily_limit_for(surface)

    with :ok <- check_bucket("qai:burst:#{me_file_id}", 60, burst_limit, now),
         :ok <- check_bucket("qai:daily:#{surface}:#{me_file_id}", 86_400, daily_limit, now) do
      :ok
    else
      {:deny, :burst} -> {:error, :burst_limit}
      {:deny, :daily} -> {:error, :daily_limit}
    end
  end

  @doc """
  Atomically increments `bucket_key` within a fixed window of `window_seconds`.
  Resets the counter when `window_ends_at <= now`.

  Fails open (`:ok`) and logs an error if the database check fails so a
  rate-limiter outage never drops Qai replies or invites.
  """
  def check_bucket(bucket_key, window_seconds, limit, now \\ nil)
      when is_binary(bucket_key) and is_integer(window_seconds) and window_seconds > 0 and
             is_integer(limit) and limit > 0 do
    now = (now || DateTime.utc_now()) |> DateTime.truncate(:second)
    window_ends_at = DateTime.add(now, window_seconds, :second)

    sql = """
    INSERT INTO qai_rate_limit_buckets (bucket_key, count, window_ends_at, inserted_at, updated_at)
    VALUES ($1, 1, $2, $3, $3)
    ON CONFLICT (bucket_key) DO UPDATE SET
      count = CASE
        WHEN qai_rate_limit_buckets.window_ends_at <= $3 THEN 1
        ELSE qai_rate_limit_buckets.count + 1
      END,
      window_ends_at = CASE
        WHEN qai_rate_limit_buckets.window_ends_at <= $3 THEN $2
        ELSE qai_rate_limit_buckets.window_ends_at
      END,
      updated_at = $3
    RETURNING count
    """

    try do
      case repo().query(sql, [bucket_key, window_ends_at, now]) do
        {:ok, %{rows: [[count]]}} ->
          if count <= limit do
            :ok
          else
            kind = if window_seconds <= 60, do: :burst, else: :daily
            {:deny, kind}
          end

        {:ok, other} ->
          log_failure("check_bucket", bucket_key, {:unexpected_result, other})
          :ok

        {:error, error} ->
          log_failure("check_bucket", bucket_key, error)
          :ok
      end
    rescue
      error ->
        log_failure("check_bucket", bucket_key, error)
        :ok
    catch
      kind, reason ->
        log_failure("check_bucket", bucket_key, {kind, reason})
        :ok
    end
  end

  @doc "Deletes expired rate-limit bucket rows. Fails safe and returns `0` on DB error."
  def prune_expired(now \\ nil) do
    now = (now || DateTime.utc_now()) |> DateTime.truncate(:second)

    try do
      {deleted, _} =
        from(b in "qai_rate_limit_buckets", where: b.window_ends_at <= ^now)
        |> repo().delete_all()

      deleted
    rescue
      error ->
        log_failure("prune_expired", "qai:prune", error)
        0
    catch
      kind, reason ->
        log_failure("prune_expired", "qai:prune", {kind, reason})
        0
    end
  end

  def burst_limit_per_minute do
    case qai_config(:burst_limit_per_minute, @default_burst_per_minute) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_burst_per_minute
    end
  end

  def daily_limit_for(:messages), do: Messaging.daily_llm_turn_limit()

  def daily_limit_for(:web) do
    case qai_config(:web_daily_turn_limit, @default_web_daily_limit) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_web_daily_limit
    end
  end

  defp repo do
    qai_config(:rate_limiter_repo, Repo)
  end

  defp qai_config(key, default) do
    Application.get_env(:qlarius, :qai, [])
    |> Keyword.get(key, default)
  end

  defp log_failure(op, bucket_key, error) do
    Logger.error(
      "Qai.RateLimiter #{op} failed open bucket=#{bucket_prefix(bucket_key)} reason=#{format_error(error)}"
    )
  end

  defp bucket_prefix(bucket_key) when is_binary(bucket_key) do
    case String.split(bucket_key, ":") do
      [a, b, c | _] when b == "daily" -> "#{a}:#{b}:#{c}"
      [a, b | _] -> "#{a}:#{b}"
      [a] -> a
    end
  end

  defp format_error(%Postgrex.Error{postgres: %{code: code, message: message}}) do
    "Postgrex.Error(#{code}): #{message}"
  end

  defp format_error(error) when is_exception(error) do
    "#{inspect(error.__struct__)}: #{Exception.message(error)}"
  end

  defp format_error({kind, reason}), do: "#{kind}: #{inspect(reason)}"
  defp format_error(other), do: inspect(other)
end
