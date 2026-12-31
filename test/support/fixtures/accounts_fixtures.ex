defmodule Qlarius.AccountsFixtures do
  @moduledoc """
  Users as `Qlarius.Accounts.register_new_user/3` creates them, without tags.

  Use `Qlarius.WidgetAuthFixtures.registered_user_fixture/1` when a test needs
  the sex and age tags. That one inserts traits with fixed IDs, so tests using
  it can't be async.
  """

  import Ecto.Query

  alias Qlarius.Accounts
  alias Qlarius.Accounts.{Scope, UserToken}
  alias Qlarius.Repo

  def unique_user_alias, do: "user-#{System.unique_integer([:positive])}"

  def valid_user_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{alias: unique_user_alias(), date_of_birth: ~D[1990-01-01]})
  end

  def user_fixture(attrs \\ %{}) do
    {:ok, %{user: user}} = attrs |> valid_user_attributes() |> Accounts.register_new_user()
    user
  end

  def user_scope_fixture(user \\ user_fixture()), do: Scope.for_user(user)

  def override_token_inserted_at(token, inserted_at) when is_binary(token) do
    Repo.update_all(from(t in UserToken, where: t.token == ^token),
      set: [inserted_at: inserted_at]
    )
  end
end
