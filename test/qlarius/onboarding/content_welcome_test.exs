defmodule Qlarius.Onboarding.ContentWelcomeTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Accounts
  alias Qlarius.Onboarding.ContentWelcome
  alias Qlarius.Qlink.Urls

  test "snapshot reports spendable funds from the new MeFile allowance" do
    {:ok, %{me_file: me_file}} =
      Accounts.register_new_user(%{
        alias: "funds-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+1555010#{:rand.uniform(8999) + 1000}"
      })

    snap = ContentWelcome.snapshot(me_file)

    assert snap.funds_positive?
    assert Decimal.compare(snap.funds, 0) == :gt
    assert is_integer(snap.ads_count)
    assert is_boolean(snap.ads_pending?)
  end

  test "handoff_url lands on the public app home with safe return_to" do
    url = ContentWelcome.handoff_url("setup", "/tiqit/arqade/29")

    assert String.starts_with?(url, Urls.public_app_origin())
    assert url =~ "/home?"
    assert url =~ "from=content_welcome"
    assert url =~ "next=setup"
    assert url =~ "return_to=%2Ftiqit%2Farqade%2F29"
  end

  test "handoff_url carries a trusted publisher origin_url" do
    dest =
      ContentWelcome.resolve_destination(origin_url: "https://publisher.example/article/1?x=1")

    url = ContentWelcome.handoff_url("content", dest)

    assert url =~ "next=content"
    assert url =~ "origin_url=" <> URI.encode_www_form("https://publisher.example/article/1?x=1")
    refute url =~ "return_to="
  end

  test "handoff_url drops unsafe return_to values and widget paths" do
    refute ContentWelcome.handoff_url("content", "https://evil.example/phish") =~ "evil.example"
    refute ContentWelcome.handoff_url("content", "/widgets/ads_ext/SPLIT") =~ "return_to="
    refute ContentWelcome.content_return_path(%{}, "/widgets/arqade/1")
  end

  test "sanitize_origin_url allows http(s) publisher pages and rejects open redirects" do
    assert ContentWelcome.sanitize_origin_url("https://news.example/story") ==
             "https://news.example/story"

    assert ContentWelcome.sanitize_origin_url("http://127.0.0.1:8765/publisher.html") ==
             "http://127.0.0.1:8765/publisher.html"

    refute ContentWelcome.sanitize_origin_url("javascript:alert(1)")
    refute ContentWelcome.sanitize_origin_url("https://user:pass@evil.example/")
    refute ContentWelcome.sanitize_origin_url("/tiqit/arqade/29")
  end

  test "resolve_destination prefers origin over path and never returns widget paths" do
    assert ContentWelcome.resolve_destination(
             origin_url: "https://publisher.example/p",
             path: "/widgets/ads_ext/x"
           ) == {:origin, "https://publisher.example/p"}

    assert ContentWelcome.resolve_destination(path: "/widgets/ads_ext/x") == :none

    assert ContentWelcome.resolve_destination(
             intent: %{"return_to" => "/tiqit/arqade/29"},
             path: "/widgets/ads_ext/x"
           ) == {:path, "/tiqit/arqade/29"}
  end

  test "content_return_path prefers the intent path" do
    assert ContentWelcome.content_return_path(%{"return_to" => "/tiqit/arqade/29"}, "/home") ==
             "/tiqit/arqade/29"

    assert ContentWelcome.content_return_path(%{}, "/tiqit/arqade/29") == "/tiqit/arqade/29"

    assert ContentWelcome.content_return_path(%{"return_to" => "/connect"}, "/tiqit/arqade/29") ==
             nil
  end
end
