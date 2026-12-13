defmodule Qlarius.YouData.MeFileTagExportTest do
  use Qlarius.DataCase, async: true

  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts
  alias Qlarius.Accounts.{Scope, User}
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.MeFileTagExport

  @mobile "+1 (555) 123-4567"

  setup do
    owner =
      Repo.insert!(%User{
        alias: "owner-#{System.unique_integer([:positive])}",
        mobile_number_encrypted: @mobile
      })

    file =
      Repo.insert!(%MeFile{
        user_id: owner.id,
        display_name: "Pat Person",
        date_of_birth: ~D[1990-04-04],
        sponster_token: "secret-token-xyz",
        referral_code: "REFCODE99"
      })

    %{
      scope: %Scope{true_user: owner, user: %{owner | me_file: file}},
      me_file: file,
      category: insert_category!("General")
    }
  end

  test "owner receives all three levels, including Very personal text and child answers", ctx do
    everyday = insert_trait!(ctx.category, "Favorite Color")

    personal =
      insert_trait!(ctx.category, "Home Zip Code")
      |> change(sensitivity_score: 1)
      |> Repo.update!()

    private =
      insert_trait!(ctx.category, "Personal goals")
      |> change(sensitivity_score: 2)
      |> Repo.update!()

    child = insert_trait!(nil, "Sleep better", parent_trait_id: private.id)
    insert_tag!(ctx.me_file, everyday, "Blue")
    insert_tag!(ctx.me_file, personal, "60614")
    insert_tag!(ctx.me_file, private, "Run a marathon")
    insert_tag!(ctx.me_file, child, nil)

    assert {:ok, json} = MeFileTagExport.for_owner(ctx.scope)
    assert json =~ "Favorite Color"
    assert json =~ "Blue"
    assert json =~ "60614"
    assert json =~ "Personal goals"
    assert json =~ "Sleep better"
    assert json =~ "Run a marathon"
  end

  test "only the signed-in user's active MeFile can be exported", ctx do
    owner = ctx.scope.true_user
    other = Repo.insert!(%User{alias: "other-#{System.unique_integer([:positive])}"})
    other_file = Repo.insert!(%MeFile{user_id: other.id})
    other_scope = %{ctx.scope | user: %{other | me_file: other_file}}
    mismatched = %{ctx.scope | user: %{owner | me_file: other_file}}

    assert {:error, :no_me_file} = MeFileTagExport.for_owner(nil)
    assert {:error, :no_me_file} = MeFileTagExport.for_owner(mismatched)
    assert {:error, :no_me_file} = MeFileTagExport.for_owner(other_scope)

    assert {:ok, _} = Accounts.create_proxy_user(owner.id, other.id)
    assert {:ok, _} = Accounts.activate_proxy_user(owner.id, other.id)
    assert {:ok, _} = MeFileTagExport.for_owner(other_scope)
    assert {:error, :no_me_file} = MeFileTagExport.for_owner(ctx.scope)
  end

  test "json is the taxonomy and leaves out account identifiers", ctx do
    for {name, value} <- [
          {"Favorite Color", "Blue"},
          {"Home Zip Code", "60614"},
          {"Mobile Phone", @mobile},
          {"Email", "pat@example.com"},
          {"Notes", "call me 5551234567 tonight"}
        ] do
      insert_tag!(ctx.me_file, insert_trait!(ctx.category, name), value)
    end

    assert {:ok, json} = MeFileTagExport.for_owner(ctx.scope)

    assert json =~ ~s("schema": "qlarius.mefile")
    assert json =~ "Favorite Color"
    assert json =~ "Blue"
    assert json =~ "60614"

    refute json =~ "5551234567"
    refute json =~ "555-123-4567"
    refute json =~ "pat@example.com"
    refute json =~ "secret-token"
    refute json =~ "Pat Person"
    refute json =~ "1990-04-04"
    refute json =~ "REFCODE99"
    refute json =~ "me_file_id"
    refute json =~ ctx.scope.true_user.alias
    refute json =~ "Mobile Phone"
    refute json =~ "display_name"
    refute json =~ "sponster_token"
    refute json =~ "user_id"
  end
end
