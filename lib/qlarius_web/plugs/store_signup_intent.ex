defmodule QlariusWeb.Plugs.StoreSignupIntent do
  @moduledoc false

  import Plug.Conn

  alias Qlarius.Accounts.SignupIntent

  def init(opts), do: opts

  def call(conn, _opts) do
    stored = get_session(conn, SignupIntent.session_key())

    case SignupIntent.merge_request(stored, conn.params) do
      {:replace, intent} ->
        put_session(conn, SignupIntent.session_key(), intent)

      :keep ->
        if is_nil(SignupIntent.from_session(stored)) and is_map(stored) do
          delete_session(conn, SignupIntent.session_key())
        else
          conn
        end
    end
  end
end
