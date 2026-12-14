defmodule QlariusWeb.Auth.SignupIntentController do
  @moduledoc false

  use QlariusWeb, :controller

  alias Qlarius.Accounts.SignupIntent

  def cancel(conn, %{"id" => id}) when is_binary(id) do
    stored = get_session(conn, SignupIntent.session_key())

    conn =
      if SignupIntent.same_attempt?(stored, id) do
        conn
        |> delete_session(SignupIntent.session_key())
        |> delete_session(:user_return_to)
      else
        conn
      end

    send_resp(conn, 204, "")
  end

  def cancel(conn, _params), do: send_resp(conn, 204, "")
end
