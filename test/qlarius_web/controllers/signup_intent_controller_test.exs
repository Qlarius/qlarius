defmodule QlariusWeb.SignupIntentControllerTest do
  use QlariusWeb.ConnCase, async: true

  alias Qlarius.Accounts.SignupIntent

  test "cancel clears only the matching attempt", %{conn: conn} do
    first = SignupIntent.blank()
    second = SignupIntent.blank()

    conn =
      conn
      |> init_test_session(%{})
      |> put_session(SignupIntent.session_key(), first)
      |> put_session(:user_return_to, "/wallet")

    kept = post(conn, "/auth/signup_intent/cancel", %{"id" => second["id"]})
    assert get_session(kept, SignupIntent.session_key())["id"] == first["id"]
    assert get_session(kept, :user_return_to) == "/wallet"

    cleared = post(conn, "/auth/signup_intent/cancel", %{"id" => first["id"]})
    refute get_session(cleared, SignupIntent.session_key())
    refute get_session(cleared, :user_return_to)
  end
end
