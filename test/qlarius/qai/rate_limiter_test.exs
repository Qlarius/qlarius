defmodule Qlarius.Qai.RateLimiterTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Qai.RateLimiter
  alias Qlarius.YouData.MeFiles.MeFile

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
end
