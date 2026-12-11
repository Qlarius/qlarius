defmodule QlariusWeb.Plugs.ClientIpTest do
  use QlariusWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias Qlarius.Accounts
  alias Qlarius.Repo
  alias QlariusWeb.Plugs.ClientIp

  setup do
    Logger.metadata(remote_ip: nil)
    on_exit(fn -> Logger.metadata(remote_ip: nil) end)
    :ok
  end

  defp call(peer_ip, headers) do
    conn = %{Plug.Test.conn(:get, "/") | remote_ip: peer_ip}
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
    ClientIp.call(conn, ClientIp.init([]))
  end

  describe "trusted 10.0.0.0/8 proxy range" do
    test "derives client IP from X-Forwarded-For walking right to left" do
      conn = call({10, 0, 0, 1}, [{"x-forwarded-for", "198.51.100.1, 10.0.0.2"}])
      assert conn.remote_ip == {198, 51, 100, 1}
      assert Logger.metadata()[:remote_ip] == "198.51.100.1"
    end

    test "ignores spoofed leftmost X-Forwarded-For entries" do
      conn = call({10, 1, 2, 3}, [{"x-forwarded-for", "1.2.3.4, 203.0.113.9, 10.4.5.6"}])
      assert conn.remote_ip == {203, 0, 113, 9}
      assert Logger.metadata()[:remote_ip] == "203.0.113.9"
    end

    test "supports multiple X-Forwarded-For headers in order" do
      conn =
        call({10, 0, 0, 1}, [
          {"x-forwarded-for", "1.2.3.4"},
          {"x-forwarded-for", "198.51.100.77, 10.0.0.9"}
        ])

      assert conn.remote_ip == {198, 51, 100, 77}
    end

    test "unwraps IPv4-mapped IPv6 peer from dual-stack socket" do
      # ::ffff:10.1.2.3
      mapped_peer = {0, 0, 0, 0, 0, 0xFFFF, 0x0A01, 0x0203}
      conn = call(mapped_peer, [{"x-forwarded-for", "203.0.113.42"}])
      assert conn.remote_ip == {203, 0, 113, 42}
      assert Logger.metadata()[:remote_ip] == "203.0.113.42"
    end

    test "accepts IPv6 client addresses in X-Forwarded-For" do
      conn = call({10, 0, 0, 1}, [{"x-forwarded-for", "2001:db8::1, 10.0.0.2"}])
      assert conn.remote_ip == {8193, 3512, 0, 0, 0, 0, 0, 1}
      assert Logger.metadata()[:remote_ip] == "2001:db8::1"
    end

    test "does not trust cf-connecting-ip or other headers" do
      conn = call({10, 0, 0, 1}, [{"cf-connecting-ip", "203.0.113.9"}])
      assert conn.remote_ip == {10, 0, 0, 1}
      assert Logger.metadata()[:remote_ip] == "10.0.0.1"
    end

    test "does not strip non-10/8 private ranges (only 10.0.0.0/8 is trusted)" do
      conn = call({10, 0, 0, 1}, [{"x-forwarded-for", "203.0.113.9, 192.168.1.5"}])
      assert conn.remote_ip == {192, 168, 1, 5}
    end

    test "leaves remote_ip alone for unparseable, missing, or all-proxy headers" do
      assert call({10, 0, 0, 1}, [{"x-forwarded-for", "203.0.113.9, not-an-ip"}]).remote_ip ==
               {10, 0, 0, 1}

      assert call({10, 0, 0, 1}, []).remote_ip == {10, 0, 0, 1}
      assert call({10, 0, 0, 1}, [{"x-forwarded-for", "10.0.0.2, 10.0.0.3"}]).remote_ip == {10, 0, 0, 1}
    end
  end

  describe "untrusted peers" do
    test "ignores X-Forwarded-For when connecting peer is outside 10.0.0.0/8" do
      for peer <- [{127, 0, 0, 1}, {192, 168, 1, 10}, {172, 16, 0, 1}, {198, 51, 100, 5}] do
        conn = call(peer, [{"x-forwarded-for", "203.0.113.9"}])
        assert conn.remote_ip == peer
        assert Logger.metadata()[:remote_ip] == ClientIp.format_ip(peer)
      end
    end
  end

  describe "sign-in tracking and request logging integration" do
    test "stores real client IP in users.last_sign_in_ip behind 10.0.0.0/8 LB" do
      n = System.unique_integer([:positive])

      {:ok, %{user: user}} =
        Accounts.register_new_user(%{
          alias: "ip-track-#{n}",
          role: "user",
          date_of_birth: ~D[1990-01-01],
          mobile_number:
            "+1555#{rem(n, 9_000_000) |> Integer.to_string() |> String.pad_leading(7, "0")}"
        })

      token = Accounts.generate_user_login_token(user.id)

      conn =
        %{build_conn() | remote_ip: {10, 12, 34, 56}}
        |> put_req_header("x-forwarded-for", "1.1.1.1, 198.51.100.88, 10.12.34.99")
        |> get(~p"/auto_login/#{token}")

      assert redirected_to(conn) == ~p"/"
      assert Repo.reload!(user).last_sign_in_ip == "198.51.100.88"
    end

    test "includes remote_ip in Phoenix request log lines" do
      prev_level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: prev_level) end)

      log =
        capture_log([metadata: [:request_id, :remote_ip]], fn ->
          %{build_conn() | remote_ip: {10, 1, 2, 3}}
          |> put_req_header("x-forwarded-for", "203.0.113.55, 10.1.2.4")
          |> get(~p"/hi")
        end)

      assert log =~ "remote_ip=203.0.113.55"
      assert log =~ "GET /hi"
    end

    test "default_formatter metadata includes :remote_ip" do
      formatter_cfg = Application.get_env(:logger, :default_formatter, [])
      assert :remote_ip in Keyword.get(formatter_cfg, :metadata, [])
    end
  end
end
