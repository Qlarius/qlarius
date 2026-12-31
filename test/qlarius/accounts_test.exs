defmodule Qlarius.AccountsTest do
  use Qlarius.DataCase, async: true

  import Qlarius.AccountsFixtures

  alias Qlarius.Accounts
  alias Qlarius.Accounts.{User, UserLoginToken, UserToken}
  alias Qlarius.Wallets.LedgerHeader

  describe "register_new_user/3" do
    test "creates the user with a MeFile and an empty wallet" do
      attrs = valid_user_attributes()

      assert {:ok, %{user: user, me_file: me_file}} = Accounts.register_new_user(attrs)

      assert user.alias == attrs.alias
      assert me_file.user_id == user.id
      assert me_file.date_of_birth == attrs.date_of_birth
      assert me_file.referral_code

      header = Repo.get_by!(LedgerHeader, me_file_id: me_file.id)
      assert Decimal.equal?(header.balance, 0)
      refute header.description =~ user.alias
    end

    test "requires an alias" do
      assert {:error, :user, changeset, _} = Accounts.register_new_user(%{})
      assert %{alias: ["can't be blank"]} = errors_on(changeset)
    end

    test "rejects a mobile number that is already registered, however it is written" do
      user_fixture(%{mobile_number: "+14155552671"})

      assert {:error, :user, changeset, _} =
               Accounts.register_new_user(
                 valid_user_attributes(%{mobile_number: "(415) 555-2671"})
               )

      assert %{mobile_number_hash: ["has already been taken"]} = errors_on(changeset)
    end
  end

  describe "user lookups" do
    test "get_user_by_phone_number/1 finds the user with or without the country code" do
      %{id: id} = user_fixture(%{mobile_number: "+14155552671"})

      for number <- ["4155552671", "14155552671", "+14155552671"] do
        assert %User{id: ^id} = Accounts.get_user_by_phone_number(number)
      end

      refute Accounts.get_user_by_phone_number("4155550000")
    end

    test "get_user_by_alias/1 and alias_available?/1 agree" do
      %{id: id, alias: user_alias} = user_fixture()

      assert %User{id: ^id} = Accounts.get_user_by_alias(user_alias)
      refute Accounts.alias_available?(user_alias)

      unused = unique_user_alias()
      refute Accounts.get_user_by_alias(unused)
      assert Accounts.alias_available?(unused)
    end

    test "get_user!/1 raises for an unknown id" do
      %{id: id} = user_fixture()

      assert %User{id: ^id} = Accounts.get_user!(id)
      assert_raise Ecto.NoResultsError, fn -> Accounts.get_user!(-1) end
    end
  end

  describe "update_user/2" do
    test "saves valid settings and rejects an unknown timezone" do
      user = user_fixture()

      assert {:ok, %User{timezone: "America/Chicago"}} =
               Accounts.update_user(user, %{timezone: "America/Chicago"})

      assert {:error, changeset} = Accounts.update_user(user, %{timezone: "Mars/Olympus"})
      assert %{timezone: ["is invalid"]} = errors_on(changeset)
    end
  end

  describe "session tokens" do
    setup do
      user = user_fixture()
      %{user: user, token: Accounts.generate_user_session_token(user)}
    end

    test "find the user with the wallet loaded", %{user: user, token: token} do
      assert session_user = Accounts.get_user_by_session_token(token)
      assert session_user.id == user.id
      assert %LedgerHeader{} = session_user.me_file.ledger_header
    end

    test "stop working after 60 days", %{token: token} do
      override_token_inserted_at(token, days_ago(59))
      assert Accounts.get_user_by_session_token(token)

      override_token_inserted_at(token, days_ago(61))
      refute Accounts.get_user_by_session_token(token)
    end

    test "are not found once deleted", %{token: token} do
      assert Accounts.delete_user_session_token(token) == :ok
      refute Accounts.get_user_by_session_token(token)
    end

    test "are separate from remember-me tokens", %{user: user, token: token} do
      remember_me = Accounts.generate_user_remember_me_token(user)

      assert Accounts.get_user_by_remember_me_token(remember_me).id == user.id
      refute Accounts.get_user_by_session_token(remember_me)
      refute Accounts.get_user_by_remember_me_token(token)
    end

    test "delete_all_user_tokens/1 leaves other users signed in", %{user: user} do
      Accounts.generate_user_remember_me_token(user)
      other_token = Accounts.generate_user_session_token(user_fixture())

      Accounts.delete_all_user_tokens(user)

      refute Repo.get_by(UserToken, user_id: user.id)
      assert Accounts.get_user_by_session_token(other_token)
    end
  end

  describe "login tokens" do
    test "sign the user in once" do
      %{id: id} = user_fixture()
      token = Accounts.generate_user_login_token(id)

      assert %User{id: ^id} = Accounts.get_user_by_login_token(token)
      refute Accounts.get_user_by_login_token(token)
    end

    test "are rejected once expired" do
      token = Accounts.generate_user_login_token(user_fixture().id)
      expired_at = DateTime.utc_now(:second) |> DateTime.add(-1, :second)

      UserLoginToken
      |> Repo.get_by!(token: token)
      |> change(expires_at: expired_at)
      |> Repo.update!()

      refute Accounts.get_user_by_login_token(token)
    end
  end

  defp days_ago(days), do: NaiveDateTime.utc_now(:second) |> NaiveDateTime.add(-days, :day)
end
