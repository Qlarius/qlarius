defmodule Qlarius.Accounts.AcknowledgementsTest do
  use Qlarius.DataCase, async: true

  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts
  alias Qlarius.Accounts.{Acknowledgements, UserAcknowledgement}
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.MeFiles.MeFileTag

  defp account(attrs \\ %{}) do
    alias_name = "ack-#{System.unique_integer([:positive])}"
    {:ok, result} = Accounts.register_new_user(Map.put(attrs, :alias, alias_name))
    result
  end

  defp trait(score) do
    parent =
      insert_trait!(insert_category!("Food"), "Favorite dishes")
      |> change(sensitivity_score: score)
      |> Repo.update!()

    child = insert_trait!(nil, "Curry", parent_trait_id: parent.id)
    {parent, child}
  end

  test "reading the notice at signup is not accepting it; tapping it in an editor is" do
    %{user: user, me_file: file} = account()
    {personal, _} = trait(1)
    {:ok, _} = Acknowledgements.record_notice(file.id, user.id, "connect")
    assert Acknowledgements.notice_seen?(file.id)
    assert Acknowledgements.notice_required?(file.id, personal.id)

    {:ok, row} = Acknowledgements.record_acceptance(file.id, user.id, "me_file_builder")
    {:ok, again} = Acknowledgements.record_acceptance(file.id, user.id, "me_file")
    assert again.id == row.id
    assert Acknowledgements.accepted?(file.id)

    %{user: earlier, me_file: earlier_file} = account()
    {:ok, _} = Acknowledgements.record_notice(earlier_file.id, earlier.id, "me_file")
    refute Acknowledgements.notice_required?(earlier_file.id, personal.id)
  end

  test "both writes preserve existing tags until the first tap and then work across screens" do
    %{user: user, me_file: file} = account()
    {parent, child} = trait(2)
    {other, other_child} = trait(2)
    original = insert_trait!(nil, "Pad Thai", parent_trait_id: parent.id)
    previous = insert_tag!(file, original, original.trait_name)
    assert Acknowledgements.notice_required?(file.id, parent.id)

    assert {:error, :sensitivity_notice_required} =
             MeFiles.create_replace_mefile_tags(file.id, parent.id, [child.id], user.id)

    assert {:error, :sensitivity_notice_required} =
             MeFiles.create_replace_mefile_tags(file.id, parent.id, [child.id], user.id, %{})

    assert Repo.get(MeFileTag, previous.id)
    refute Repo.exists?(UserAcknowledgement)
    assert {:ok, row} = Acknowledgements.record_notice(file.id, user.id, "me_file_builder")
    assert {:ok, duplicate} = Acknowledgements.record_notice(file.id, user.id, "me_file")
    assert duplicate.id == row.id
    assert duplicate.screen == "me_file_builder"
    assert duplicate.acknowledged_at == row.acknowledged_at
    assert row.kind == "sensitivity_notice_seen"
    assert row.version == Acknowledgements.notice().version
    assert Repo.aggregate(UserAcknowledgement, :count) == 1
    refute Acknowledgements.notice_required?(file.id, other.id)
    assert :ok = MeFiles.create_replace_mefile_tags(file.id, parent.id, [child.id], user.id)

    assert :ok =
             MeFiles.create_replace_mefile_tags(file.id, other.id, [other_child.id], user.id, %{})

    refute Repo.get(MeFileTag, previous.id)
  end

  test "a different persona and an older text revision each require a fresh notice" do
    %{user: owner, me_file: file} = account()
    %{me_file: persona} = account(%{true_user_id: owner.id})
    {parent, _} = trait(2)
    {:ok, row} = Acknowledgements.record_notice(file.id, owner.id, "me_file_builder")

    Repo.insert!(%UserAcknowledgement{
      user_id: owner.id,
      me_file_id: persona.id,
      kind: row.kind,
      version: "old",
      screen: "builder",
      acknowledged_at: DateTime.utc_now()
    })

    refute Acknowledgements.notice_required?(file.id, parent.id)
    assert Acknowledgements.notice_required?(persona.id, parent.id)
    assert {:ok, new} = Acknowledgements.record_notice(persona.id, owner.id, "me_file")
    assert new.user_id == owner.id
    assert new.me_file_id == persona.id
    assert Repo.aggregate(UserAcknowledgement, :count) == 3
  end

  test "Everyday, clearing and Prefer not to say do not record or require a notice" do
    %{user: user, me_file: file} = account()
    {everyday, answer} = trait(0)
    {personal, personal_answer} = trait(1)
    {parent, child} = trait(2)

    skip =
      insert_trait!(nil, "Prefer not to say", parent_trait_id: parent.id)
      |> change(is_skipped_tag: true)
      |> Repo.update!()

    refute Acknowledgements.notice_required?(file.id, everyday.id)
    assert :ok = MeFiles.create_replace_mefile_tags(file.id, everyday.id, [answer.id], user.id)
    assert Acknowledgements.notice_required?(file.id, personal.id)

    assert {:error, :sensitivity_notice_required} =
             MeFiles.create_replace_mefile_tags(
               file.id,
               personal.id,
               [personal_answer.id],
               user.id
             )

    assert :ok = MeFiles.create_replace_mefile_tags(file.id, parent.id, [skip.id], user.id, %{})
    assert :ok = MeFiles.create_replace_mefile_tags(file.id, parent.id, [], user.id)

    assert {:error, :sensitivity_notice_required} =
             MeFiles.create_replace_mefile_tags(file.id, parent.id, [skip.id, child.id], user.id)

    assert {:error, :invalid_trait_answer} =
             MeFiles.create_replace_mefile_tags(file.id, everyday.id, [child.id], user.id)

    refute Repo.exists?(UserAcknowledgement)
  end

  test "no invented agreement and no partial signup when the checkbox isn't checked" do
    account()
    attrs = %{alias: "incomplete", signup_acknowledgements: %{terms_agreed: false}}
    assert {:error, :acknowledgements, :terms_not_agreed, _} = Accounts.register_new_user(attrs)
    refute Accounts.get_user_by_alias("incomplete")
    refute Repo.exists?(UserAcknowledgement)
  end
end
