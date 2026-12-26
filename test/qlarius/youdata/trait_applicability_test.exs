defmodule Qlarius.YouData.TraitApplicabilityTest do
  use Qlarius.DataCase, async: true

  import Qlarius.MeCPFixtures

  alias Qlarius.MeCP.Capsules.Scope
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.TraitApplicability
  alias Qlarius.YouData.Traits.TraitRelationship

  test "a rule needs any active non-Skip answer on the same MeFile, without recursive inference" do
    me_file = Repo.insert!(%MeFile{})
    other = Repo.insert!(%MeFile{})
    activities = insert_trait!(nil, "Activities")
    golf = insert_trait!(nil, "Golf", parent_trait_id: activities.id)
    tennis = insert_trait!(nil, "Tennis", parent_trait_id: activities.id)

    skip =
      insert_trait!(nil, "Skip", parent_trait_id: activities.id)
      |> change(is_skipped_tag: true)
      |> Repo.update!()

    handicap = insert_trait!(nil, "Handicap")
    follow_up = insert_trait!(nil, "Follow-up")
    handicap_value = insert_trait!(nil, "Single figures", parent_trait_id: handicap.id)

    prerequisite!(handicap, golf)
    prerequisite!(handicap, tennis)
    prerequisite!(handicap, skip)
    prerequisite!(follow_up, handicap_value)

    Repo.insert!(%TraitRelationship{
      trait_id: activities.id,
      related_trait_id: golf.id,
      kind: "requires"
    })

    ids = [activities.id, handicap.id, follow_up.id, handicap.id]
    insert_tag!(me_file, skip, "Skip")
    insert_tag!(other, golf, "Golf")

    assert TraitApplicability.allowed_parent_ids(me_file.id, ids) == MapSet.new([activities.id])

    assert TraitApplicability.allowed_parent_ids(other.id, ids) ==
             MapSet.new([activities.id, handicap.id])

    tennis_tag = insert_tag!(me_file, tennis, "Tennis")
    golf_tag = insert_tag!(me_file, golf, "Golf")

    assert TraitApplicability.allowed_parent_ids(me_file.id, ids) ==
             MapSet.new([activities.id, handicap.id])

    Repo.delete!(golf_tag)

    assert TraitApplicability.allowed_parent_ids(me_file.id, ids) ==
             MapSet.new([activities.id, handicap.id])

    tennis |> change(is_active: false) |> Repo.update!()
    assert TraitApplicability.allowed_parent_ids(me_file.id, ids) == MapSet.new([activities.id])

    golf |> change(is_active: false) |> Repo.update!()
    assert TraitApplicability.allowed_parent_ids(other.id, ids) == MapSet.new([activities.id])

    tennis |> change(is_active: true) |> Repo.update!()
    activities |> change(is_active: false) |> Repo.update!()
    assert TraitApplicability.allowed_parent_ids(me_file.id, [handicap.id]) == MapSet.new()

    Repo.delete!(tennis_tag)
    insert_tag!(me_file, handicap_value, "Single figures")

    assert TraitApplicability.allowed_parent_ids(me_file.id, ids) ==
             MapSet.new([activities.id, follow_up.id])
  end

  test "public and scoped reads reject any restricted rule, even with an allowed alternative" do
    me_file = Repo.insert!(%MeFile{})
    casual = insert_category!("Casual")
    private = insert_category!("Private")
    activities = insert_trait!(casual, "Activities")
    sensitive = insert_trait!(private, "Sensitive")
    sensitive |> change(sensitivity_score: 2, is_active: false) |> Repo.update!()

    golf = insert_trait!(nil, "Golf", parent_trait_id: activities.id)
    secret = insert_trait!(nil, "Secret", parent_trait_id: sensitive.id)
    handicap = insert_trait!(casual, "Handicap")
    clubs = insert_trait!(casual, "Clubs")
    outside = insert_trait!(private, "Outside")

    prerequisite!(handicap, golf)
    prerequisite!(handicap, secret)
    prerequisite!(clubs, golf)
    insert_tag!(me_file, golf, "Golf")

    ids = [handicap.id, clubs.id, outside.id]
    assert TraitApplicability.allowed_parent_ids(me_file.id, ids) == MapSet.new(ids)

    assert TraitApplicability.allowed_parent_ids(me_file.id, ids, protected_triggers: false) ==
             MapSet.new([clubs.id, outside.id])

    scope = Scope.new(category_ids: [casual.id])

    assert TraitApplicability.allowed_parent_ids(me_file.id, ids, scope: scope) ==
             MapSet.new([clubs.id])

    scope = Scope.new(trait_ids: [clubs.id])
    assert TraitApplicability.allowed_parent_ids(me_file.id, ids, scope: scope) == MapSet.new()

    scope = %{Scope.all() | include_very_personal: true}

    assert TraitApplicability.allowed_parent_ids(me_file.id, ids, scope: scope) == MapSet.new(ids)

    assert TraitApplicability.allowed_parent_ids(me_file.id, ids,
             scope: scope,
             protected_triggers: false
           ) == MapSet.new([clubs.id, outside.id])
  end

  defp prerequisite!(dependent, answer) do
    Repo.insert!(%TraitRelationship{
      kind: "prerequisite",
      trait_id: dependent.id,
      related_trait_id: answer.id
    })
  end
end
