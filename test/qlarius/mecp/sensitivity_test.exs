defmodule Qlarius.MeCP.SensitivityTest do
  use Qlarius.DataCase, async: true

  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts.{Scope, User}
  alias Qlarius.MeCP
  alias Qlarius.MeCP.{AccessLog, Capsules, Export, Grants, Oracle, Suggestions, Tools}
  alias Qlarius.YouData.MeFiles.MeFile

  setup do
    owner = Repo.insert!(%User{alias: "owner-#{System.unique_integer([:positive])}"})
    file = Repo.insert!(%MeFile{user_id: owner.id})
    client = insert_client!()
    grant = insert_grant!(file, client, %{user_id: owner.id, scope: %{}})
    category = insert_category!("Topics")

    everyday = insert_trait!(category, "Everyday topic")
    personal = classified_trait!(category, "Personal topic", 1)
    private = classified_trait!(category, "Confidentialtopic", 2) |> survey_trait!()
    child = insert_trait!(nil, "Hiddenanswer", parent_trait_id: private.id)
    insert_tag!(file, everyday, "Visible answer")
    insert_tag!(file, personal, "Personal answer")
    insert_tag!(file, private, "Hidden free text")
    insert_tag!(file, child, nil)

    %{
      scope: %Scope{true_user: owner, user: owner},
      me_file: file,
      grant: grant,
      client: client,
      category: category,
      everyday: everyday,
      personal: personal,
      private: private,
      child: child
    }
  end

  defp classified_trait!(category, name, score) do
    category |> insert_trait!(name) |> change(sensitivity_score: score) |> Repo.update!()
  end

  defp assert_filtered(text) do
    assert text =~ "Visible answer"
    assert text =~ "Personal answer"
    refute text =~ "Confidentialtopic"
    refute text =~ "Hiddenanswer"
    refute text =~ "Hidden free text"
  end

  test "existing full-scope grants, ungranted capsules and exports exclude level 2", ctx do
    refute ctx.grant.include_very_personal
    assert {:ok, rendered} = MeCP.request_capsule(ctx.grant)
    assert_filtered(rendered)

    assert [%{response_shape: %{"traits" => 2, "values" => 2}}] =
             AccessLog.list_events_for_grant(ctx.grant.id)

    assert {:ok, export} = MeCP.request_export(ctx.grant)
    assert_filtered(Jason.encode!(export))

    file = MeCP.load_me_file(ctx.me_file.id)
    assert_filtered(Capsules.compile(file))
    assert_filtered(Jason.encode!(Export.build(file)))
    refute MapSet.member?(Grants.allowed_trait_ids(nil), ctx.private.id)

    injected =
      insert_grant!(ctx.me_file, ctx.client, %{
        include_very_personal: true,
        scope: %{"include_very_personal" => true}
      })

    refute injected.include_very_personal
    assert {:ok, rendered} = MeCP.request_capsule(%{injected | include_very_personal: true})
    assert_filtered(rendered)
  end

  test "refuses all oracle forms for held and missing private traits without hints or suggestions",
       ctx do
    missing = classified_trait!(ctx.category, "Unansweredtopic", 2) |> survey_trait!()

    for ref <- [
          ctx.private.id,
          ctx.private.trait_name,
          ctx.child.id,
          ctx.child.trait_name,
          missing.id
        ],
        question <- [
          {:has_trait, ref},
          {:trait_values, ref},
          {:value_in, ref, ["Hiddenanswer"]},
          {:bucket, ref, [{"yes", ["Hiddenanswer"]}]}
        ] do
      assert {:error, :out_of_scope} = MeCP.ask(ctx.grant, question)
    end

    result = Tools.call(ctx.grant, "ask_me", %{"form" => "has_trait", "trait_id" => ctx.child.id})
    assert Tools.error?(result)
    assert Tools.result_text(result) == "refused: out_of_scope"
    assert {:error, :out_of_scope} = Suggestions.create_suggestion(ctx.grant, ctx.child.id)
    assert :skipped = Suggestions.observe_gap(ctx.grant, missing.id)
    assert AccessLog.list_events_for_grant(ctx.grant.id) == []

    assert {:ok, []} = Oracle.search_traits(ctx.grant, "Hiddenanswer Unansweredtopic")
    assert Repo.aggregate(Suggestions.TagSuggestion, :count) == 0
  end

  test "only the selected connection includes level 2 until switched off, even with stale tools",
       ctx do
    other = insert_grant!(ctx.me_file, ctx.client, %{user_id: ctx.scope.true_user.id})
    assert {:ok, enabled} = Grants.set_include_very_personal(ctx.scope, ctx.grant.id, true)
    assert enabled.include_very_personal
    assert enabled.tier == 3
    assert {:ok, rendered} = MeCP.request_capsule(ctx.grant)
    assert rendered =~ "Hiddenanswer"
    assert rendered =~ "Hidden free text"
    assert {:ok, export} = MeCP.request_export(ctx.grant)
    assert Jason.encode!(export) =~ "Hiddenanswer"
    assert {:ok, true} = MeCP.ask(ctx.grant, {:has_trait, ctx.child.id})
    assert {:ok, [%{has_data: true}]} = Oracle.search_traits(ctx.grant, "Hiddenanswer")
    assert MapSet.member?(Grants.allowed_trait_ids(ctx.grant), ctx.private.id)
    assert {:ok, suggestion} = Suggestions.create_suggestion(ctx.grant, ctx.private.id)
    assert Suggestions.pending_for_trait?(ctx.me_file.id, ctx.private.id)

    assert {:ok, rendered} = MeCP.request_capsule(other)
    assert_filtered(rendered)
    assert {:ok, export} = MeCP.request_export(other)
    assert_filtered(Jason.encode!(export))
    assert {:error, :out_of_scope} = MeCP.ask(other, {:has_trait, ctx.private.id})
    assert {:error, :out_of_scope} = Suggestions.create_suggestion(other, ctx.private.id)
    assert_filtered(Jason.encode!(Export.build(MeCP.load_me_file(ctx.me_file.id))))

    assert {:ok, _} = Grants.set_include_very_personal(ctx.scope, ctx.grant.id, false)
    assert {:ok, export} = MeCP.request_export(enabled)
    assert_filtered(Jason.encode!(export))
    assert_filtered(Tools.result_text(Tools.call(enabled, "get_capsule", %{})))
    assert {:error, :out_of_scope} = Oracle.ask(enabled, {:has_trait, ctx.child.id})
    assert {:ok, []} = Oracle.search_traits(enabled, "Hiddenanswer")
    refute MapSet.member?(Grants.allowed_trait_ids(enabled), ctx.private.id)
    assert {:error, :out_of_scope} = Suggestions.create_suggestion(enabled, ctx.private.id)
    assert Suggestions.list_pending_for_me_file(ctx.me_file.id) == []
    refute Suggestions.pending_for_trait?(ctx.me_file.id, ctx.private.id)
    assert Suggestions.pending_count_for_me_file(ctx.me_file.id) == 0
    refute Suggestions.suggested_trait_for_me_file(ctx.me_file.id, suggestion.id)
  end

  test "only the true owner can change included levels, and changes are logged outside the budget",
       ctx do
    other = Repo.insert!(%User{alias: "other-#{System.unique_integer([:positive])}"})
    impersonating = %{ctx.scope | true_user: other}
    legacy = insert_grant!(ctx.me_file, ctx.client, %{})

    for grant <- [ctx.grant, legacy] do
      assert {:error, :not_found} =
               Grants.set_include_very_personal(impersonating, grant.id, true)

      assert {:ok, _} = Grants.set_include_very_personal(ctx.scope, grant.id, true)
      assert {:ok, _} = Grants.set_include_very_personal(ctx.scope, grant.id, true)
      assert {:ok, _} = Grants.set_include_very_personal(ctx.scope, grant.id, false)
      assert [off, on] = AccessLog.list_events_for_grant(grant.id)
      assert on.kind == "sensitivity_change"
      assert off.kind == "sensitivity_change"

      assert on.response_shape == %{
               "actor_user_id" => ctx.scope.true_user.id,
               "include_very_personal" => true
             }

      assert off.response_shape["include_very_personal"] == false
      assert AccessLog.disclosure_count_since(grant.id, grant.inserted_at) == 0
    end
  end

  test "including level 2 cannot override changed scope, tier or revocation", ctx do
    {:ok, enabled} = Grants.set_include_very_personal(ctx.scope, ctx.grant.id, true)

    for scope <- [%{"category_ids" => []}, %{"trait_ids" => [ctx.everyday.id]}] do
      Repo.update!(change(enabled, scope: scope))
      assert {:error, :out_of_scope} = MeCP.ask(enabled, {:has_trait, ctx.private.id})
      assert {:ok, rendered} = MeCP.request_capsule(enabled)
      refute rendered =~ "Hiddenanswer"
      assert {:ok, []} = Oracle.search_traits(enabled, "Hiddenanswer")
      assert {:error, :out_of_scope} = Suggestions.create_suggestion(enabled, ctx.private.id)
    end

    Repo.update!(change(enabled, tier: 1))
    assert {:error, :insufficient_tier} = MeCP.request_capsule(enabled)
    assert {:error, :insufficient_tier} = MeCP.ask(enabled, {:has_trait, ctx.private.id})
    assert {:ok, _} = Grants.revoke_grant(enabled)
    assert {:error, :revoked} = MeCP.request_capsule(enabled)
    assert {:error, :revoked} = Grants.set_include_very_personal(ctx.scope, enabled.id, true)
    assert Grants.allowed_trait_ids(enabled) == MapSet.new()
  end
end
