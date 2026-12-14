defmodule Qlarius.Onboarding.SetupInviteTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Accounts
  alias Qlarius.Onboarding.{SetupInvite, SetupPause}

  setup do
    {:ok, %{user: user, me_file: me_file}} =
      Accounts.register_new_user(%{
        alias: "invite-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+1555010#{:rand.uniform(8999) + 1000}"
      })

    %{user: user, me_file: me_file}
  end

  test "show? is false until content welcome marks setup as skipped", %{
    user: user,
    me_file: me_file
  } do
    refute SetupInvite.show?(me_file, user)

    SetupInvite.mark_skipped_setup(me_file.id)
    assert SetupInvite.skipped_setup?(me_file.id)
    assert SetupInvite.show?(me_file, user)
  end

  test "Later suppresses the invite for the local day", %{user: user, me_file: me_file} do
    SetupInvite.mark_skipped_setup(me_file.id)
    SetupInvite.defer(me_file, user)

    assert SetupPause.active?(me_file.id)
    refute SetupInvite.show?(me_file, user)
  end

  test "dismiss suppresses the invite without pausing all setup", %{
    user: user,
    me_file: me_file
  } do
    SetupInvite.mark_skipped_setup(me_file.id)
    SetupInvite.dismiss(me_file.id)

    refute SetupInvite.show?(me_file, user)
    refute SetupPause.active?(me_file.id)
  end
end
