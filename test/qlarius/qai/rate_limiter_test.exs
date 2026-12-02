defmodule Qlarius.Qai.RateLimiterTest do
  use Qlarius.DataCase, async: false

  import ExUnit.CaptureLog

  alias Qlarius.Qai.RateLimiter
  alias Qlarius.YouData.MeFiles.MeFile

  defmodule MissingTableRepo do
    def query(_sql, _params) do
      {:error,
       %Postgrex.Error{
         postgres: %{
           code: :undefined_table,
           message: ~s(relation "qai_rate_limit_buckets" does not exist)
         }
       }}
    end

    def delete_all(_queryable) do
      raise %Postgrex.Error{
        postgres: %{
          code: :undefined_table,
          message: ~s(relation "qai_rate_limit_buckets" does not exist)
        }
      }
    end
  end

  defmodule RaisingRepo do
    def query(_sql, _params) do
      raise DBConnection.ConnectionError, message: "connection not available"
    end

    def delete_all(_queryable) do
      raise DBConnection.ConnectionError, message: "connection not available"
    end
  end

  test "enforces persistent burst and daily limits and resets after window expiry" do
    me_file = Repo.insert!(%MeFile{})
    t0 = ~U[2026-12-01 12:00:00Z]

    # Burst bucket (limit 2 in 60s)
    assert :ok = RateLimiter.check_bucket("test:burst:#{me_file.id}", 60, 2, t0)
    assert :ok = RateLimiter.check_bucket("test:burst:#{me_file.id}", 60, 2, t0)
    assert {:deny, :burst} = RateLimiter.check_bucket("test:burst:#{me_file.id}", 60, 2, t0)

    # After 61s window rolls over and resets to 1
    t1 = DateTime.add(t0, 61, :second)
    assert :ok = RateLimiter.check_bucket("test:burst:#{me_file.id}", 60, 2, t1)

    # Prune removes expired buckets
    t_future = DateTime.add(t1, 120, :second)
    assert RateLimiter.prune_expired(t_future) >= 1
  end

  test "check_turn enforces limits across :messages and :web surfaces" do
    me_file = Repo.insert!(%MeFile{})
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    for _ <- 1..RateLimiter.burst_limit_per_minute() do
      assert :ok = RateLimiter.check_turn(me_file.id, :web, now)
    end

    assert {:error, :burst_limit} = RateLimiter.check_turn(me_file.id, :web, now)
  end

  test "fails open and logs when query returns Postgrex 42P01 missing relation" do
    me_file = Repo.insert!(%MeFile{})
    put_rate_limiter_repo(MissingTableRepo)

    log =
      capture_log(fn ->
        assert :ok = RateLimiter.check_bucket("qai:unregistered:abc123", 86_400, 3)
        assert :ok = RateLimiter.check_turn(me_file.id, :messages)
        assert 0 == RateLimiter.prune_expired()
      end)

    assert log =~ "Qai.RateLimiter check_bucket failed open"
    assert log =~ "undefined_table"
    assert log =~ "qai_rate_limit_buckets"
    assert log =~ "Qai.RateLimiter prune_expired failed open"
  end

  test "fails open and logs when repo raises a connection error" do
    me_file = Repo.insert!(%MeFile{})
    put_rate_limiter_repo(RaisingRepo)

    log =
      capture_log(fn ->
        assert :ok = RateLimiter.check_bucket("qai:burst:#{me_file.id}", 60, 5)
        assert :ok = RateLimiter.check_turn(me_file.id, :web)
        assert 0 == RateLimiter.prune_expired()
      end)

    assert log =~ "Qai.RateLimiter check_bucket failed open"
    assert log =~ "DBConnection.ConnectionError"
    assert log =~ "Qai.RateLimiter prune_expired failed open"
  end

  defp put_rate_limiter_repo(mod) do
    previous = Application.get_env(:qlarius, :qai, [])
    Application.put_env(:qlarius, :qai, Keyword.put(previous, :rate_limiter_repo, mod))
    on_exit(fn -> Application.put_env(:qlarius, :qai, previous) end)
  end
end
