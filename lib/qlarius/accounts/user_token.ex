defmodule Qlarius.Accounts.UserToken do
  use Ecto.Schema
  import Ecto.Query
  alias Qlarius.Accounts.UserToken

  @rand_size 32

  # The remember-me cookie stores the session token itself, so this window
  # is the real "stay signed in" lifetime; the cookie's own max_age matches.
  @session_validity_in_days 60
  @remember_me_validity_in_days 60
  @qai_signin_validity_in_minutes 10
  @qai_signin_context "qai_signin"

  schema "user_tokens" do
    field :token, :binary
    field :context, :string
    field :sent_to, :string
    belongs_to :user, Qlarius.Accounts.User

    timestamps(updated_at: false)
  end

  def build_session_token(user) do
    token = :crypto.strong_rand_bytes(@rand_size)
    {token, %UserToken{token: token, context: "session", user_id: user.id}}
  end

  def build_remember_me_token(user) do
    token = :crypto.strong_rand_bytes(@rand_size)
    {token, %UserToken{token: token, context: "remember_me", user_id: user.id}}
  end

  def verify_session_token_query(token) do
    query =
      from token in by_token_and_context_query(token, "session"),
        join: user in assoc(token, :user),
        where: token.inserted_at > ago(@session_validity_in_days, "day"),
        select: user

    {:ok, query}
  end

  def verify_remember_me_token_query(token) do
    query =
      from token in by_token_and_context_query(token, "remember_me"),
        join: user in assoc(token, :user),
        where: token.inserted_at > ago(@remember_me_validity_in_days, "day"),
        select: user

    {:ok, query}
  end

  def by_token_and_context_query(token, context) do
    from UserToken, where: [token: ^token, context: ^context]
  end

  def by_user_and_contexts_query(user, :all) do
    from t in UserToken, where: t.user_id == ^user.id
  end

  def by_user_and_contexts_query(user, [_ | _] = contexts) do
    from t in UserToken, where: t.user_id == ^user.id and t.context in ^contexts
  end

  def qai_signin_validity_in_minutes, do: @qai_signin_validity_in_minutes

  @doc """
  Builds a short-lived, single-use, hashed sign-in token for on-demand Qai
  Messages handoffs. Returns `{url_token, %UserToken{}}` where `url_token` is
  sent in the link and only its SHA-256 digest is stored in the database.
  """
  def build_qai_signin_token(user, return_to \\ "/home") do
    url_token = :crypto.strong_rand_bytes(@rand_size) |> Base.url_encode64(padding: false)
    hashed_token = hash_qai_signin_token(url_token)

    {url_token,
     %UserToken{
       token: hashed_token,
       context: @qai_signin_context,
       sent_to: return_to,
       user_id: user.id
     }}
  end

  def verify_qai_signin_token_query(url_token) when is_binary(url_token) do
    hashed_token = hash_qai_signin_token(url_token)

    from t in UserToken,
      where:
        t.token == ^hashed_token and
          t.context == ^@qai_signin_context and
          t.inserted_at > ago(@qai_signin_validity_in_minutes, "minute")
  end

  def expired_qai_signin_tokens_query do
    from t in UserToken,
      where:
        t.context == ^@qai_signin_context and
          t.inserted_at <= ago(@qai_signin_validity_in_minutes, "minute")
  end

  defp hash_qai_signin_token(url_token) do
    :crypto.hash(:sha256, url_token)
  end
end
