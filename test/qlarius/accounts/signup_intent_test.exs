defmodule Qlarius.Accounts.SignupIntentTest do
  use ExUnit.Case, async: true

  alias Qlarius.Accounts.SignupIntent

  @now ~U[2026-06-01 12:00:00Z]

  test "task beats brand, and a referral is not a destination" do
    {:replace, intent} =
      SignupIntent.merge_request(
        nil,
        %{
          "return_to" => "/text/qai",
          "utm_brand" => "sponster",
          "ref" => "FRIEND"
        },
        @now
      )

    assert SignupIntent.destination(intent, account: :new) == "/text/qai"
  end

  test "each brand maps to its page when there is no task" do
    for {brand, path} <- [
          {"youdata", "/me_file"},
          {"sponster", "/ads"},
          {"tiqit", "/tiqit/arqade"},
          {"qai", "/text/qai"}
        ] do
      {:replace, intent} = SignupIntent.merge_request(nil, %{"utm_brand" => brand}, @now)
      assert SignupIntent.destination(intent, account: :new) == path
    end
  end

  test "unknown brand and referral alone use essentials for a new account and home for a returning one" do
    intent = SignupIntent.blank(@now)

    assert SignupIntent.destination(intent,
             account: :new,
             essentials_path: "/me_file_builder?survey_id=9"
           ) == "/me_file_builder?survey_id=9"

    assert SignupIntent.destination(intent, account: :returning) == "/home"

    assert SignupIntent.merge_request(nil, %{"utm_brand" => "nope", "ref" => "FRIEND"}, @now) ==
             :keep
  end

  test "a second visit replaces the first target" do
    {:replace, first} = SignupIntent.merge_request(nil, %{"return_to" => "/ads"}, @now)
    {:replace, second} = SignupIntent.merge_request(first, %{"return_to" => "/wallet"}, @now)

    assert second["return_to"] == "/wallet"
    assert second["id"] != first["id"]
    assert SignupIntent.destination(second) == "/wallet"
  end

  test "a visit with no target keeps the current attempt" do
    {:replace, first} = SignupIntent.merge_request(nil, %{"return_to" => "/ads"}, @now)
    assert SignupIntent.merge_request(first, %{}, @now) == :keep
  end

  test "nonlocal, auth, and expired targets are dropped" do
    assert SignupIntent.merge_request(nil, %{"return_to" => "https://evil.example/phish"}, @now) ==
             :keep

    assert SignupIntent.merge_request(nil, %{"return_to" => "//evil.example"}, @now) == :keep
    assert SignupIntent.merge_request(nil, %{"return_to" => "/connect?popup=1"}, @now) == :keep

    {:replace, stored} = SignupIntent.merge_request(nil, %{"return_to" => "/ads"}, @now)

    assert SignupIntent.from_session(stored, DateTime.add(@now, 31 * 60, :second)) == nil
  end

  test "a protected-page return fills only when the attempt has no task" do
    intent = SignupIntent.fill_return_to(SignupIntent.blank(@now), "/wallet")
    assert SignupIntent.destination(intent) == "/wallet"

    {:replace, explicit} = SignupIntent.merge_request(nil, %{"return_to" => "/ads"}, @now)
    assert SignupIntent.fill_return_to(explicit, "/wallet")["return_to"] == "/ads"
  end
end
