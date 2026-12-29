defmodule QlariusWeb.Api.Admin.TiqitClassControllerTest do
  use QlariusWeb.ConnCase, async: false

  alias Qlarius.Accounts
  alias Qlarius.Accounts.{AdminApiTokens, Scope, User}
  alias Qlarius.ContentSharing
  alias Qlarius.Repo

  alias Qlarius.Tiqit.Arcade.{
    Arcade,
    Catalog,
    ContentGroup,
    ContentPiece,
    Creators,
    Tiqit,
    TiqitClass
  }

  setup do
    admin =
      %User{}
      |> User.registration_changeset(%{
        "alias" => "tiqit-price-#{System.unique_integer([:positive])}"
      })
      |> Ecto.Changeset.put_change(:role, "admin")
      |> Repo.insert!()

    {:ok, _token, raw} = AdminApiTokens.issue(admin, "prices")

    {:ok, creator} =
      Creators.create_creator(%{"name" => "Price #{System.unique_integer([:positive])}"})

    catalog =
      %Catalog{creator_id: creator.id}
      |> Catalog.changeset(%{
        name: "Cat #{System.unique_integer([:positive])}",
        url: "https://example.com/#{System.unique_integer([:positive])}",
        type: :catalog,
        group_type: :show,
        piece_type: :episode
      })
      |> Repo.insert!()

    group =
      %ContentGroup{catalog_id: catalog.id}
      |> ContentGroup.changeset(%{title: "Show"})
      |> Repo.insert!()

    piece =
      %ContentPiece{content_group_id: group.id}
      |> ContentPiece.changeset(%{title: "Pilot", date_published: ~D[2025-01-01]})
      |> Repo.insert!()

    other =
      %ContentPiece{content_group_id: group.id}
      |> ContentPiece.changeset(%{title: "Second", date_published: ~D[2025-01-02]})
      |> Repo.insert!()

    %{
      token: raw,
      admin: admin,
      catalog: catalog,
      group: group,
      piece: piece,
      other: other
    }
  end

  test "rejects unauthenticated price writes", %{piece: piece} do
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post(
        ~p"/api/admin/tiqit_classes",
        Jason.encode!(%{
          content_piece_id: piece.id,
          duration_hours: 3,
          price: "0.20"
        })
      )

    assert %{"error" => "unauthorized"} = json_response(conn, 401)
  end

  test "rejects a non-admin token", %{token: token, admin: admin, piece: piece} do
    admin |> Ecto.Changeset.change(role: "user") |> Repo.update!()

    conn =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes", %{
        content_piece_id: piece.id,
        duration_hours: 3,
        price: "0.20"
      })

    assert %{"error" => "forbidden"} = json_response(conn, 403)
  end

  test "creates, updates, and deletes a piece price", %{token: token, piece: piece} do
    created =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes", %{
        content_piece_id: piece.id,
        duration_hours: 3,
        price: "0.20"
      })
      |> json_response(201)

    assert created["dry_run"] == false
    assert created["result"] == "applied"

    assert [%{"action" => "create", "scope" => "content_piece", "after_price" => "0.20"}] =
             created["records"]

    id = hd(created["records"])["tiqit_class_id"]
    assert Decimal.equal?(Repo.get!(TiqitClass, id).price, Decimal.new("0.20"))

    updated =
      token
      |> authed()
      |> patch(~p"/api/admin/tiqit_classes/#{id}", %{price: "0.35"})
      |> json_response(200)

    assert [%{"action" => "update", "before_price" => "0.20", "after_price" => "0.35"}] =
             updated["records"]

    deleted =
      token
      |> authed()
      |> delete(~p"/api/admin/tiqit_classes/#{id}")
      |> json_response(200)

    assert [%{"action" => "delete", "before_price" => "0.35", "after_price" => nil}] =
             deleted["records"]

    refute Repo.get(TiqitClass, id)
  end

  test "writes catalog and group prices and rejects a second scope", %{
    token: token,
    catalog: catalog,
    group: group
  } do
    catalog_body =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes", %{
        catalog_id: catalog.id,
        duration_hours: 24,
        price: "0.75"
      })
      |> json_response(201)

    assert hd(catalog_body["records"])["object_name"] == catalog.name

    group_body =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes", %{
        content_group_id: group.id,
        duration_hours: nil,
        price: "1.00"
      })
      |> json_response(201)

    assert hd(group_body["records"])["duration_hours"] == nil
    assert hd(group_body["records"])["scope"] == "content_group"

    both =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes", %{
        catalog_id: catalog.id,
        content_group_id: group.id,
        duration_hours: 3,
        price: "0.10"
      })
      |> json_response(422)

    assert both["error"] == "invalid_tiqit_scope"
  end

  test "rejects a bad price, a bad duration, and a duplicate duration", %{
    token: token,
    piece: piece
  } do
    insert_class(piece, 3, "0.10")

    bad_price =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes", %{
        content_piece_id: piece.id,
        duration_hours: 24,
        price: "0.123"
      })
      |> json_response(422)

    assert bad_price["error"] == "invalid_price"

    bad_duration =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes", %{
        content_piece_id: piece.id,
        duration_hours: 0,
        price: "0.10"
      })
      |> json_response(422)

    assert bad_duration["error"] == "invalid_duration"

    duplicate =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes", %{
        content_piece_id: piece.id,
        duration_hours: 3,
        price: "0.40"
      })
      |> json_response(422)

    assert duplicate["error"] == "duplicate_duration"
  end

  test "dry run writes nothing and matches the real run shape", %{token: token, piece: piece} do
    class = insert_class(piece, 3, "0.10")

    dry =
      token
      |> authed()
      |> patch(~p"/api/admin/tiqit_classes/#{class.id}?dry_run=true", %{price: "0.40"})
      |> json_response(200)

    assert dry["dry_run"] == true
    assert dry["result"] == "would_apply"
    assert Decimal.equal?(Repo.get!(TiqitClass, class.id).price, Decimal.new("0.10"))

    real =
      token
      |> authed()
      |> patch(~p"/api/admin/tiqit_classes/#{class.id}", %{price: "0.40"})
      |> json_response(200)

    assert Map.drop(dry, ["dry_run", "result"]) == Map.drop(real, ["dry_run", "result"])
    assert real["dry_run"] == false
    assert Decimal.equal?(Repo.get!(TiqitClass, class.id).price, Decimal.new("0.40"))
  end

  test "bulk rolls back when a later operation is invalid", %{token: token, piece: piece} do
    class = insert_class(piece, 3, "0.10")

    body =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes/bulk", %{
        ops: [
          %{
            op: "upsert",
            content_piece_id: piece.id,
            duration_hours: 3,
            price: "0.50"
          },
          %{
            op: "upsert",
            content_piece_id: piece.id,
            duration_hours: 24,
            price: "-1.00"
          }
        ]
      })
      |> json_response(422)

    assert body["error"] == "invalid_price"
    assert Decimal.equal?(Repo.get!(TiqitClass, class.id).price, Decimal.new("0.10"))
    refute Repo.get_by(TiqitClass, content_piece_id: piece.id, duration_hours: 24)
  end

  test "overwrite fills a group grid and skips a delete blocked by an unclaimed gift", %{
    token: token,
    group: group,
    piece: piece,
    other: other
  } do
    kept = insert_class(piece, 3, "0.10")
    gifted = insert_class(piece, 24, "0.25")
    insert_class(other, 3, "0.10")
    insert_class(other, 720, "0.75")
    send_gift(gifted, group, piece)

    body =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes/bulk", %{
        scope: "content_group_pieces",
        object_id: group.id,
        mode: "overwrite",
        remove_missing: true,
        grid: [
          %{duration_hours: 3, price: "0.30"},
          %{duration_hours: 168, price: "0.60"}
        ]
      })
      |> json_response(200)

    assert body["totals"]["by_action"]["update"] == 2
    assert body["totals"]["by_action"]["create"] == 2
    assert body["totals"]["by_action"]["delete"] == 1
    assert body["totals"]["by_action"]["skip"] == 1
    assert body["totals"]["by_scope"]["content_piece"] == 6

    skipped = Enum.find(body["records"], &(&1["reason"] == "unclaimed_gift"))
    assert skipped["action"] == "skip"
    assert skipped["tiqit_class_id"] == gifted.id
    assert Repo.get(TiqitClass, gifted.id)
    refute Repo.get_by(TiqitClass, content_piece_id: other.id, duration_hours: 720)
    assert Decimal.equal?(Repo.get!(TiqitClass, kept.id).price, Decimal.new("0.30"))
  end

  test "fill_missing adds only absent durations", %{token: token, piece: piece} do
    insert_class(piece, 3, "0.10")

    body =
      token
      |> authed()
      |> post(~p"/api/admin/tiqit_classes/bulk", %{
        dry_run: true,
        scope: "content_piece",
        object_id: piece.id,
        mode: "fill_missing",
        grid: [
          %{duration_hours: 3, price: "0.90"},
          %{duration_hours: 24, price: "0.25"}
        ]
      })
      |> json_response(200)

    assert body["dry_run"] == true
    assert Enum.map(body["records"], & &1["action"]) == ["skip", "create"]
    assert hd(body["records"])["reason"] == "already_present"

    assert Decimal.equal?(
             Repo.get_by!(TiqitClass, content_piece_id: piece.id, duration_hours: 3).price,
             Decimal.new("0.10")
           )

    refute Repo.get_by(TiqitClass, content_piece_id: piece.id, duration_hours: 24)
  end

  test "a price change and a delete leave a completed purchase in place", %{
    token: token,
    piece: piece
  } do
    class = insert_class(piece, 3, "0.10")
    scope = buyer_scope()
    assert :ok = Arcade.purchase_tiqit(scope, class)

    token
    |> authed()
    |> patch(~p"/api/admin/tiqit_classes/#{class.id}", %{price: "0.80"})
    |> json_response(200)

    tiqit = Repo.get_by!(Tiqit, tiqit_class_id: class.id)
    assert Decimal.equal?(tiqit.price, Decimal.new("0.10"))

    token
    |> authed()
    |> delete(~p"/api/admin/tiqit_classes/#{class.id}")
    |> json_response(200)

    tiqit = Repo.get!(Tiqit, tiqit.id)
    assert is_nil(tiqit.tiqit_class_id)
    assert Decimal.equal?(tiqit.price, Decimal.new("0.10"))
    assert Arcade.has_valid_tiqit?(scope, piece)
  end

  test "content writes still reject price fields", %{token: token, piece: piece} do
    body =
      token
      |> authed()
      |> patch(~p"/api/admin/content_pieces/#{piece.id}", %{price: "1.00"})
      |> json_response(422)

    assert body["error"] == "price_not_writable"
  end

  defp authed(token), do: build_conn() |> put_req_header("authorization", "Bearer #{token}")

  defp insert_class(piece, duration, price) do
    %TiqitClass{content_piece_id: piece.id}
    |> TiqitClass.changeset(%{duration_hours: duration, price: Decimal.new(price)})
    |> Repo.insert!()
  end

  defp buyer_scope do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "buyer-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    Scope.for_user(user)
  end

  defp send_gift(class, group, piece) do
    {:ok, _gift} =
      ContentSharing.create_gift(buyer_scope(), %{
        tiqit_class_id: class.id,
        content_group_id: group.id,
        content_piece_id: piece.id
      })
  end
end
