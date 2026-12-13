defmodule Qlarius.YouData.TraitSensitivityScoreTest do
  use Qlarius.DataCase, async: true

  import Qlarius.MeCPFixtures

  alias Qlarius.YouData.{TraitAudit, TraitManager}
  alias Qlarius.YouData.Traits.Trait

  test "parents default to Everyday and accept all three scores from forms and JSON" do
    parent = insert_trait!(nil, "Interests")
    assert Repo.reload!(parent).sensitivity_score == 0

    for score <- 0..2, value <- [score, to_string(score)] do
      changeset = Trait.changeset(parent, %{"sensitivity_score" => value})
      assert changeset.valid?
      assert get_field(changeset, :sensitivity_score) == score
    end
  end

  test "an omitted score is preserved; blank, null, fractional and out-of-range values fail" do
    parent = %Trait{insert_trait!(nil, "Interests") | sensitivity_score: 2}
    assert get_field(Trait.changeset(parent, %{}), :sensitivity_score) == 2

    for value <- [nil, "", " ", "two", -1, 1.5, 3] do
      changeset = Trait.changeset(parent, %{sensitivity_score: value})
      assert errors_on(changeset).sensitivity_score
    end
  end

  test "a parent must be reset before or while becoming a child" do
    parent = insert_trait!(nil, "Interests")
    topic = %Trait{insert_trait!(nil, "Gardening") | sensitivity_score: 1}
    assert errors_on(Trait.changeset(topic, %{parent_trait_id: parent.id})).sensitivity_score
    assert Trait.changeset(topic, %{parent_trait_id: parent.id, sensitivity_score: 0}).valid?
  end

  test "a stale edit cannot overwrite the score or log a false prior value" do
    scope = %{true_user: %{id: 1}}
    parent = insert_trait!(nil, "Interests")
    parent |> change(sensitivity_score: 1) |> Repo.update!()

    assert {:error, changeset} =
             TraitManager.update_parent_trait(scope, parent, %{"sensitivity_score" => 2})

    assert errors_on(changeset).sensitivity_score
    assert Repo.reload!(parent).sensitivity_score == 1
    assert TraitAudit.list(parent.id) == []
  end

  test "Postgres rejects an out-of-range parent score without a changeset" do
    parent = insert_trait!(nil, "Interests")

    assert_raise Postgrex.Error, ~r/traits_sensitivity_score_check/, fn ->
      Repo.update_all(from(t in Trait, where: t.id == ^parent.id), set: [sensitivity_score: 3])
    end
  end

  test "Postgres rejects a nonzero child score without a changeset" do
    parent = insert_trait!(nil, "Interests")
    child = insert_trait!(nil, "Gardening", parent_trait_id: parent.id)

    assert_raise Postgrex.Error, ~r/traits_sensitivity_score_check/, fn ->
      Repo.update_all(from(t in Trait, where: t.id == ^child.id), set: [sensitivity_score: 1])
    end
  end
end
