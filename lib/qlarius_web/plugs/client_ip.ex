defmodule QlariusWeb.Plugs.ClientIp do
  @moduledoc """
  Derives `conn.remote_ip` from `X-Forwarded-For` when the connecting peer is
  in the trusted Gigalixir load-balancer range (`10.0.0.0/8`), and attaches
  `remote_ip` to `Logger.metadata/1` so request log lines include the real
  client address.

  Walks `X-Forwarded-For` from right to left, skipping trusted `10.0.0.0/8`
  proxy hops and stopping at the first non-proxy address. Because the trusted
  load balancer appends the real client address on the right, spoofed leftmost
  entries are ignored. Direct connections from outside `10.0.0.0/8` ignore
  `X-Forwarded-For` altogether.
  """

  import Plug.Conn

  require Logger

  def init(opts), do: opts

  def call(conn, _opts) do
    peer_ip = normalize_ip(conn.remote_ip)

    remote_ip =
      if trusted_proxy?(peer_ip) do
        extract_from_xff(conn) || peer_ip
      else
        peer_ip
      end

    conn = %{conn | remote_ip: remote_ip}
    Logger.metadata(remote_ip: format_ip(remote_ip))
    conn
  end

  @doc "Formats an `:inet.ip_address/0` tuple (unwrapping IPv4-mapped IPv6) as a string."
  def format_ip(ip) when is_tuple(ip) do
    ip |> normalize_ip() |> :inet.ntoa() |> to_string()
  end

  def format_ip(_), do: nil

  defp extract_from_xff(conn) do
    conn
    |> get_req_header("x-forwarded-for")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.reverse()
    |> find_client_ip()
  end

  defp find_client_ip([]), do: nil

  defp find_client_ip([raw | rest]) do
    case parse_ip(raw) do
      {:ok, ip} ->
        if trusted_proxy?(ip) do
          find_client_ip(rest)
        else
          ip
        end

      :error ->
        nil
    end
  end

  defp parse_ip(value) do
    case :inet.parse_strict_address(String.to_charlist(value)) do
      {:ok, ip} -> {:ok, normalize_ip(ip)}
      {:error, _} -> :error
    end
  end

  defp normalize_ip({0, 0, 0, 0, 0, 0xFFFF, hi, lo}) do
    {Bitwise.bsr(hi, 8), Bitwise.band(hi, 0xFF), Bitwise.bsr(lo, 8), Bitwise.band(lo, 0xFF)}
  end

  defp normalize_ip(ip), do: ip

  defp trusted_proxy?({10, _, _, _}), do: true
  defp trusted_proxy?(_), do: false
end
