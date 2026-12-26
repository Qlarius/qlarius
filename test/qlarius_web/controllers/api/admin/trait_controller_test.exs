defmodule QlariusWeb.Api.Admin.TraitControllerTest do
  use QlariusWeb.ConnCase, async: false

  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts.{AdminApiTokens, User}
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.QualityConfirmations
  alias Qlarius.YouData.Surveys.{SurveyAnswer, SurveyQuestion}
  alias Qlarius.YouData.Traits.Trait

  setup do
    admin =
      %User{}
      |> User.registration_changeset(%{
        "alias" => "api-admin-#{System.unique_integer([:positive])}"
      })
      |> Ecto.Changeset.put_change(:role, "admin")
      |> Repo.insert!()

    {:ok, _token, raw} = AdminApiTokens.issue(admin, "test")

    crafts =
      insert_category!("Hobbies")
      |> insert_trait!("Arts and Crafts")
      |> Ecto.Changeset.change(input_type: "multi_select")
      |> Repo.update!()

    pottery = insert_trait!(nil, "Pottery", parent_trait_id: crafts.id)
    %{token: raw, crafts: crafts, pottery: pottery}
  end

  defp authed(token), do: build_conn() |> put_req_header("authorization", "Bearer #{token}")

  test "an agent can build a follow-on and preview, apply and replace its prerequisite", ctx do
    bulk = ~p"/api/admin/trait_relationships/bulk"

    parent =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/traits/design_packs", %{
        "mode" => "create",
        "parent" => %{
          "trait_name" => "Pottery wheel experience",
          "input_type" => "single_select",
          "builder_headline" => "How often do you use a pottery wheel?"
        },
        "survey_question" => %{"text" => "Pottery wheel frequency"},
        "children" => [%{"trait_name" => "Weekly"}]
      })
      |> json_response(200)

    id = parent["id"]
    path = ~p"/api/admin/traits/#{id}"
    links = ~p"/api/admin/trait_relationships?trait_id=#{id}&kind=prerequisite&direction=from"
    link = %{"trait_id" => id, "related_trait_id" => ctx.pottery.id, "kind" => "prerequisite"}

    assert %{"rolled_back" => true, "results" => [%{"status" => "created"}]} =
             ctx.token
             |> authed()
             |> post(bulk, %{create: [link], dry_run: true})
             |> json_response(200)

    assert %{"relationships" => []} =
             ctx.token |> authed() |> get(links) |> json_response(200)

    assert %{"results" => [%{"relationship" => %{"id" => old_id}, "status" => "created"}]} =
             ctx.token |> authed() |> post(bulk, %{create: [link]}) |> json_response(200)

    assert %{
             "prerequisite_for_targeting" => true,
             "builder_headline" => "How often do you use a pottery wheel?"
           } =
             ctx.token
             |> authed()
             |> patch(path, %{prerequisite_for_targeting: true})
             |> json_response(200)

    other = insert_trait!(nil, "Ceramics", parent_trait_id: ctx.crafts.id)
    replacement = %{link | "related_trait_id" => other.id}

    assert %{"rolled_back" => false} =
             ctx.token
             |> authed()
             |> post(bulk, %{delete: [old_id], create: [replacement]})
             |> json_response(200)

    assert %{"relationships" => [%{"id" => new_id, "related_trait_id" => trigger_id}]} =
             ctx.token |> authed() |> get(links) |> json_response(200)

    assert trigger_id == other.id

    assert %{"errors" => %{"prerequisite" => [_]}} =
             ctx.token
             |> authed()
             |> delete(~p"/api/admin/trait_relationships/#{new_id}")
             |> json_response(422)

    ctx.token
    |> authed()
    |> patch(path, %{prerequisite_for_targeting: false})
    |> json_response(200)

    assert %{"deleted" => true} =
             ctx.token
             |> authed()
             |> delete(~p"/api/admin/trait_relationships/#{new_id}?make_unconditional=true")
             |> json_response(200)
  end

  test "parent sensitivity is returned by list, detail, search, and both catalogs", ctx do
    path = ~p"/api/admin/traits/#{ctx.crafts.id}"

    assert %{"sensitivity_score" => 2} =
             ctx.token
             |> authed()
             |> patch(path, %{"sensitivity_score" => 2})
             |> json_response(200)

    assert %{"sensitivity_score" => 2} =
             ctx.token |> authed() |> get(path) |> json_response(200)

    list = ctx.token |> authed() |> get(~p"/api/admin/traits") |> json_response(200)
    assert Enum.find(list["traits"], &(&1["id"] == ctx.crafts.id))["sensitivity_score"] == 2

    search =
      ctx.token |> authed() |> get(~p"/api/admin/trait_search?q=pottery") |> json_response(200)

    hit = Enum.find(search["results"], &(&1["trait_id"] == ctx.crafts.id))
    assert hit["sensitivity_score"] == 2
    assert hit["score"] > 2

    for catalog <- [
          ~p"/api/admin/traits_catalog",
          ~p"/api/admin/traits_catalog_with_relationships"
        ] do
      body = ctx.token |> authed() |> get(catalog) |> json_response(200)

      parent =
        body["trait_categories"]
        |> Enum.flat_map(& &1["parent_traits"])
        |> Enum.find(&(&1["id"] == ctx.crafts.id))

      assert parent["sensitivity_score"] == 2
      refute Enum.any?(parent["children"], &Map.has_key?(&1, "sensitivity_score"))
    end
  end

  test "PATCH audits actual sensitivity changes, including zero, and preserves omitted scores",
       ctx do
    for {attrs, score} <- [
          {%{"sensitivity_score" => 1}, 1},
          {%{"meta_1" => "unchanged sensitivity"}, 1},
          {%{"sensitivity_score" => 1}, 1},
          {%{"sensitivity_score" => 0}, 0}
        ] do
      assert %{"sensitivity_score" => ^score} =
               ctx.token
               |> authed()
               |> patch(~p"/api/admin/traits/#{ctx.crafts.id}", attrs)
               |> json_response(200)
    end

    body =
      ctx.token
      |> authed()
      |> get(~p"/api/admin/audit_log?trait_id=#{ctx.crafts.id}")
      |> json_response(200)

    assert [
             %{
               "token_label" => "test",
               "before" => %{"sensitivity_score" => 1},
               "after" => %{"sensitivity_score" => 0}
             },
             %{
               "token_label" => "test",
               "before" => %{"sensitivity_score" => 0},
               "after" => %{"sensitivity_score" => 1}
             }
           ] = Enum.filter(body["entries"], &(&1["action"] == "sensitivity_score"))
  end

  test "invalid parent scores and nonzero child scores return field errors", ctx do
    for {path, value} <- [
          {~p"/api/admin/traits/#{ctx.crafts.id}", nil},
          {~p"/api/admin/traits/#{ctx.crafts.id}", 3},
          {~p"/api/admin/traits/#{ctx.pottery.id}", 1},
          {~p"/api/admin/traits/#{ctx.crafts.id}/children/#{ctx.pottery.id}", 2}
        ] do
      assert %{"errors" => %{"sensitivity_score" => [_ | _]}} =
               ctx.token
               |> authed()
               |> patch(path, %{"sensitivity_score" => value})
               |> json_response(422)
    end

    assert Repo.reload!(ctx.crafts).sensitivity_score == 0
    assert Repo.reload!(ctx.pottery).sensitivity_score == 0
  end

  test "a design pack can preview a score without committing it or its audit entry", ctx do
    params = %{
      "mode" => "reform",
      "parent" => %{"id" => ctx.crafts.id, "sensitivity_score" => 2},
      "survey_question" => %{"text" => "Which crafts interest you?"},
      "children" => [%{"id" => ctx.pottery.id, "trait_name" => "Pottery"}]
    }

    for dry_run <- [true, false] do
      assert %{"sensitivity_score" => 2} =
               ctx.token
               |> authed()
               |> post(~p"/api/admin/traits/design_packs", Map.put(params, "dry_run", dry_run))
               |> json_response(200)

      assert Repo.reload!(ctx.crafts).sensitivity_score == if(dry_run, do: 0, else: 2)
      entries = Qlarius.YouData.TraitAudit.list(ctx.crafts.id)

      assert Enum.count(entries, &(&1.action == "sensitivity_score")) ==
               if(dry_run, do: 0, else: 1)
    end
  end

  test "search terms are written and read on parents and children", ctx do
    body =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{ctx.crafts.id}", %{"search_terms" => "Crafting, DIY"})
      |> json_response(200)

    assert body["search_terms"] == ["crafting", "diy"]

    body =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{ctx.crafts.id}/children/#{ctx.pottery.id}", %{
        "search_terms" => ["Ceramics", "clay"]
      })
      |> json_response(200)

    assert body["search_terms"] == ["ceramics", "clay"]

    body =
      ctx.token |> authed() |> get(~p"/api/admin/traits/#{ctx.crafts.id}") |> json_response(200)

    assert body["search_terms"] == ["crafting", "diy"]

    assert [%{"search_terms" => ["ceramics", "clay"]}] =
             body["children"] |> Enum.filter(&(&1["id"] == ctx.pottery.id))
  end

  test "leaving search_terms out keeps them; null clears them", ctx do
    ctx.crafts |> Ecto.Changeset.change(search_terms: ["crafting"]) |> Repo.update!()

    ctx.token |> authed() |> patch(~p"/api/admin/traits/#{ctx.crafts.id}", %{"meta_1" => "x"})
    assert Repo.get!(Trait, ctx.crafts.id).search_terms == ["crafting"]

    ctx.token
    |> authed()
    |> patch(~p"/api/admin/traits/#{ctx.crafts.id}", %{"search_terms" => nil})

    assert Repo.get!(Trait, ctx.crafts.id).search_terms == []
  end

  test "design packs take search terms on the parent and children", ctx do
    body =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/traits/design_packs", %{
        "mode" => "reform",
        "parent" => %{"id" => ctx.crafts.id, "search_terms" => ["handmade"]},
        "survey_question" => %{"text" => "Which crafts interest you?"},
        "children" => [
          %{
            "id" => ctx.pottery.id,
            "trait_name" => "Pottery",
            "search_terms" => ["Wheel throwing"]
          },
          %{"trait_name" => "Knitting", "search_terms" => "yarn, needles"}
        ]
      })
      |> json_response(200)

    assert body["search_terms"] == ["handmade"]
    terms = Map.new(body["children"], &{&1["trait_name"], &1["search_terms"]})
    assert terms["Pottery"] == ["wheel throwing"]
    assert terms["Knitting"] == ["yarn", "needles"]
  end

  test "PATCH /api/admin/traits/:id can set is_exclusive on a child trait", ctx do
    body =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{ctx.pottery.id}", %{"is_exclusive" => true})
      |> json_response(200)

    assert body["id"] == ctx.pottery.id
    assert body["is_exclusive"] == true
    assert Repo.get!(Trait, ctx.pottery.id).is_exclusive == true
  end

  test "design packs can set is_exclusive on children", ctx do
    body =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/traits/design_packs", %{
        "mode" => "reform",
        "parent" => %{"id" => ctx.crafts.id},
        "survey_question" => %{"text" => "Which crafts interest you?"},
        "children" => [
          %{"id" => ctx.pottery.id, "trait_name" => "Pottery", "is_exclusive" => true},
          %{"trait_name" => "Knitting"}
        ]
      })
      |> json_response(200)

    pottery = Enum.find(body["children"], &(&1["id"] == ctx.pottery.id))
    assert pottery["is_exclusive"] == true
    assert Repo.get!(Trait, ctx.pottery.id).is_exclusive == true
  end

  test "design pack dry_run validates and writes nothing", ctx do
    parent_name = "Dry Run Parent #{System.unique_integer([:positive])}"
    child_name = "Dry Run Child #{System.unique_integer([:positive])}"

    body =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/traits/design_packs", %{
        "dry_run" => true,
        "mode" => "create",
        "parent" => %{
          "trait_name" => parent_name,
          "input_type" => "multi_select"
        },
        "survey_question" => %{"text" => "Dry run question?"},
        "children" => [%{"trait_name" => child_name, "is_exclusive" => true}]
      })
      |> json_response(200)

    assert body["dry_run"] == true
    assert body["rolled_back"] == true
    assert is_integer(body["id"])
    assert body["trait_name"] == parent_name
    assert Enum.any?(body["children"], &(&1["trait_name"] == child_name))

    assert Repo.get(Trait, body["id"]) == nil
    assert Repo.get_by(Trait, trait_name: parent_name) == nil
    assert Repo.get_by(Trait, trait_name: child_name) == nil
  end

  test "catalog returns search terms on parents and children", ctx do
    ctx.crafts |> Ecto.Changeset.change(search_terms: ["crafting"]) |> Repo.update!()
    ctx.pottery |> Ecto.Changeset.change(search_terms: ["clay"]) |> Repo.update!()

    body =
      ctx.token |> authed() |> get(~p"/api/admin/traits_catalog") |> json_response(200)

    parent =
      body["trait_categories"]
      |> Enum.flat_map(& &1["parent_traits"])
      |> Enum.find(&(&1["id"] == ctx.crafts.id))

    assert parent["search_terms"] == ["crafting"]

    child = Enum.find(parent["children"], &(&1["id"] == ctx.pottery.id))
    assert child["search_terms"] == ["clay"]
  end

  test "trait search returns the ranked results the Builder and Qai see", ctx do
    ctx.pottery |> Ecto.Changeset.change(search_terms: ["ceramics"]) |> Repo.update!()

    body =
      ctx.token
      |> authed()
      |> get(~p"/api/admin/trait_search?q=ceramics&scope=all")
      |> json_response(200)

    hit = Enum.find(body["results"], &(&1["trait_id"] == ctx.crafts.id))
    assert hit["matched_values"] == ["Pottery"]
    assert hit["score"] > 1

    assert Enum.any?(
             hit["matches"],
             &(&1["field"] == "search_term" and &1["tier"] == "exact" and
                 &1["token"] == "ceramics")
           )

    missed =
      ctx.token
      |> authed()
      |> get(~p"/api/admin/trait_search?q=ceramics&scope=builder")
      |> json_response(200)

    refute Enum.any?(missed["results"], &(&1["trait_id"] == ctx.crafts.id))

    survey_trait!(ctx.crafts)

    found =
      ctx.token
      |> authed()
      |> get(~p"/api/admin/trait_search?q=ceramics&scope=builder")
      |> json_response(200)

    assert Enum.any?(found["results"], &(&1["trait_id"] == ctx.crafts.id))

    bad =
      ctx.token
      |> authed()
      |> get(~p"/api/admin/trait_search?q=ceramics&scope=nope")
      |> json_response(422)

    assert bad["error"] == "invalid_scope"
  end

  test "show returns one question and one answer when a trait has duplicates", ctx do
    survey_trait!(ctx.crafts)
    question = Repo.get_by!(SurveyQuestion, trait_id: ctx.crafts.id)

    Repo.insert!(%SurveyQuestion{
      text: "A second question about crafts",
      trait_id: ctx.crafts.id,
      active: "1",
      display_order: 2,
      added_by: 0,
      modified_by: 0
    })

    Repo.insert!(%SurveyAnswer{
      text: "Yes",
      trait_id: ctx.pottery.id,
      survey_question_id: question.id,
      display_order: 1,
      added_by: 0,
      modified_by: 0
    })

    Repo.insert!(%SurveyAnswer{
      text: "Prefer not to say",
      trait_id: ctx.pottery.id,
      survey_question_id: question.id,
      display_order: 9,
      added_by: 0,
      modified_by: 0
    })

    body =
      ctx.token |> authed() |> get(~p"/api/admin/traits/#{ctx.crafts.id}") |> json_response(200)

    assert body["survey_question"]["id"] == question.id

    child = Enum.find(body["children"], &(&1["id"] == ctx.pottery.id))
    assert child["survey_answer"]["text"] == "Yes"
  end

  test "quality fields replace, clear, and reject a bad order", ctx do
    body =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{ctx.crafts.id}", %{
        "ideal_min_tags" => 3,
        "ideal_max_tags" => 8,
        "hard_max_tags" => 15,
        "stale_days" => 365
      })
      |> json_response(200)

    assert body["ideal_min_tags"] == 3
    assert body["hard_max_tags"] == 15
    assert body["stale_days"] == 365
    assert body["expired_days"] == nil

    ctx.token
    |> authed()
    |> patch(~p"/api/admin/traits/#{ctx.crafts.id}", %{"meta_1" => "kept"})
    |> json_response(200)

    assert Repo.get!(Trait, ctx.crafts.id).ideal_min_tags == 3

    body =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{ctx.crafts.id}", %{"ideal_min_tags" => nil})
      |> json_response(200)

    assert body["ideal_min_tags"] == nil
    assert body["ideal_max_tags"] == 8

    error =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{ctx.crafts.id}", %{
        "ripen_days" => 30,
        "stale_days" => 10
      })
      |> json_response(422)

    assert error["error"] == "invalid"
    assert error["errors"]["stale_days"]
  end

  test "relationships are created, listed, canonicalized, and deleted", ctx do
    knitting = insert_trait!(nil, "Knitting", parent_trait_id: ctx.crafts.id)

    body =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/trait_relationships", %{
        "trait_id" => knitting.id,
        "related_trait_id" => ctx.pottery.id,
        "kind" => "conflicts",
        "note" => "Pick one craft"
      })
      |> json_response(201)

    relationship = body["relationship"]
    assert relationship["kind"] == "conflicts"
    assert relationship["trait_id"] == min(knitting.id, ctx.pottery.id)
    assert relationship["related_trait_id"] == max(knitting.id, ctx.pottery.id)
    assert relationship["note"] == "Pick one craft"
    assert relationship["severity"] == "hard"

    listed =
      ctx.token
      |> authed()
      |> get(~p"/api/admin/trait_relationships?trait_id=#{ctx.crafts.id}")
      |> json_response(200)

    assert Enum.map(listed["relationships"], & &1["id"]) == [relationship["id"]]

    shown =
      ctx.token |> authed() |> get(~p"/api/admin/traits/#{ctx.crafts.id}") |> json_response(200)

    assert Enum.map(shown["relationships"], & &1["id"]) == [relationship["id"]]

    duplicate =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/trait_relationships", %{
        "trait_id" => ctx.pottery.id,
        "related_trait_id" => knitting.id,
        "kind" => "conflicts"
      })
      |> json_response(422)

    assert duplicate["errors"]["trait_id"]

    self =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/trait_relationships", %{
        "trait_id" => ctx.pottery.id,
        "related_trait_id" => ctx.pottery.id,
        "kind" => "requires"
      })
      |> json_response(422)

    assert self["errors"]["related_trait_id"]

    ctx.token
    |> authed()
    |> delete(~p"/api/admin/trait_relationships/#{relationship["id"]}")
    |> json_response(200)

    ctx.token
    |> authed()
    |> delete(~p"/api/admin/trait_relationships/#{relationship["id"]}")
    |> json_response(404)
  end

  test "a new parent reports the skip child it just inserted, unless it is exempt", ctx do
    body =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/traits/#{ctx.crafts.id}/children", %{
        "children" => [%{"trait_name" => "Weaving"}]
      })
      |> json_response(201)

    assert [
             %{
               "trait_name" => "Prefer not to say",
               "is_skipped_tag" => true,
               "is_exclusive" => true
             }
           ] =
             body["inserted_children"]

    exempt =
      insert_category!("Required")
      |> insert_trait!("Birth year")
      |> Ecto.Changeset.change(%{input_type: "single_select", skip_exempt: true})
      |> Repo.update!()

    quiet =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{exempt.id}", %{"meta_1" => "year"})
      |> json_response(200)

    assert quiet["inserted_children"] == []
    assert quiet["skip_exempt"] == true
  end

  test "count rules on a single_select parent or a child are rejected", ctx do
    single =
      insert_category!("Pick")
      |> insert_trait!("Gender")
      |> Ecto.Changeset.change(input_type: "single_select")
      |> Repo.update!()

    parent_error =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{single.id}", %{"ideal_min_tags" => 1})
      |> json_response(422)

    assert parent_error["errors"]["ideal_min_tags"]

    child_error =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/traits/#{ctx.crafts.id}/children/#{ctx.pottery.id}", %{
        "ideal_max_tags" => 2
      })
      |> json_response(422)

    assert child_error["errors"]["ideal_min_tags"]
  end

  test "a suspicious relationship is saved and the warning comes back with it", ctx do
    body =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/trait_relationships", %{
        "trait_id" => ctx.pottery.id,
        "related_trait_id" => ctx.crafts.id,
        "kind" => "conflicts"
      })
      |> json_response(201)

    assert body["relationship"]["id"]
    assert "a child conflicts with its own parent" in body["warnings"]
  end

  test "conflict severity can be set, and live confirmations show in the report", ctx do
    created =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/trait_relationships", %{
        "trait_id" => ctx.pottery.id,
        "related_trait_id" => ctx.crafts.id,
        "kind" => "conflicts",
        "severity" => "soft"
      })
      |> json_response(201)

    assert created["relationship"]["severity"] == "soft"
    id = created["relationship"]["id"]

    kept =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/trait_relationships/#{id}", %{"note" => "Unusual"})
      |> json_response(200)

    assert kept["relationship"]["severity"] == "soft"
    assert kept["relationship"]["note"] == "Unusual"

    hardened =
      ctx.token
      |> authed()
      |> patch(~p"/api/admin/trait_relationships/#{id}", %{"severity" => "hard"})
      |> json_response(200)

    assert hardened["relationship"]["severity"] == "hard"

    ctx.token
    |> authed()
    |> patch(~p"/api/admin/trait_relationships/#{id}", %{"severity" => "maybe"})
    |> json_response(422)

    requires =
      ctx.token
      |> authed()
      |> post(~p"/api/admin/trait_relationships/bulk", %{
        "create" => [
          %{
            "trait_id" => ctx.pottery.id,
            "related_trait_id" => ctx.crafts.id,
            "type" => "requires",
            "severity" => "soft"
          }
        ]
      })
      |> json_response(200)

    assert hd(requires["results"])["relationship"]["severity"] == "hard"

    me_file = Repo.insert!(%MeFile{})
    assert QualityConfirmations.confirm(me_file.id, "conflict", id) == :ok
    assert QualityConfirmations.confirm(me_file.id, "count", ctx.crafts.id) == :ok

    body =
      ctx.token
      |> authed()
      |> get(~p"/api/admin/traits/integrity_report")
      |> json_response(200)

    conflict =
      Enum.find(
        body["confirmed_overrides"],
        &(&1["kind"] == "conflict" and &1["relationship_id"] == id)
      )

    count =
      Enum.find(
        body["confirmed_overrides"],
        &(&1["kind"] == "count" and &1["trait_id"] == ctx.crafts.id)
      )

    assert conflict["count"] == 1
    assert conflict["severity"] == "hard"
    assert count["count"] == 1
  end

  test "the integrity report is read only", ctx do
    body =
      ctx.token
      |> authed()
      |> get(~p"/api/admin/traits/integrity_report?skip_rate_threshold=15")
      |> json_response(200)

    assert is_map(body["summary"])
    assert is_list(body["issues"])
    assert is_list(body["skip_monitoring"])
    assert is_list(body["confirmed_overrides"])
    assert body["skip_rate_threshold"] == 0.15

    ctx.token
    |> authed()
    |> get(~p"/api/admin/traits/integrity_report?skip_rate_threshold=0.2")
    |> json_response(200)
    |> then(fn again -> assert again["skip_rate_threshold"] == 0.2 end)
  end
end
