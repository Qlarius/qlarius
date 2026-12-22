defmodule QlariusWeb.Api.Admin.TraitCategoryArtworkTest do
  use QlariusWeb.ConnCase, async: false

  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts.{AdminApiTokens, User}
  alias Qlarius.Repo
  alias Qlarius.YouData.TagRecommendations

  setup do
    admin =
      %User{}
      |> User.registration_changeset(%{"alias" => "art-#{System.unique_integer([:positive])}"})
      |> Ecto.Changeset.put_change(:role, "admin")
      |> Repo.insert!()

    {:ok, _token, raw} = AdminApiTokens.issue(admin, "test")
    category = insert_category!("Food")
    %{token: raw, category: category, path: "/api/admin/trait_categories/#{category.id}/artwork"}
  end

  defp authed(token), do: build_conn() |> put_req_header("authorization", "Bearer #{token}")

  defp png(side, height \\ nil, filler \\ "") do
    <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", side::32, height || side::32, 8, 6, 0, 0, 0>> <>
      filler <> <<0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>
  end

  defp upload(bytes, name \\ "art.png") do
    path = Path.join(System.tmp_dir!(), "art-#{System.unique_integer([:positive])}")
    File.write!(path, bytes)
    on_exit(fn -> File.rm(path) end)
    %Plug.Upload{path: path, filename: name, content_type: "image/png"}
  end

  defp put_art(ctx, theme, bytes),
    do: ctx.token |> authed() |> put("#{ctx.path}/#{theme}", %{"image" => upload(bytes)})

  test "needs an admin token", ctx do
    assert build_conn() |> get(ctx.path) |> response(401)
    assert build_conn() |> put("#{ctx.path}/light", %{}) |> response(401)
    assert build_conn() |> delete("#{ctx.path}/light") |> response(401)
  end

  test "uploads, serves, replaces and deletes one theme", ctx do
    first = png(512)
    body = ctx |> put_art("light", first) |> json_response(200)
    assert %{"theme" => "light", "width" => 512, "content_type" => "image/png"} = body

    served = get(build_conn(), body["url"])
    assert response(served, 200) == first
    assert get_resp_header(served, "content-type") == ["image/png"]
    assert get_resp_header(served, "x-content-type-options") == ["nosniff"]
    assert hd(get_resp_header(served, "cache-control")) =~ "immutable"

    replaced = ctx |> put_art("light", png(256)) |> json_response(200)
    assert replaced["url"] != body["url"]
    assert build_conn() |> get(body["url"]) |> response(404)

    assert %{"artwork" => [%{"width" => 256}]} =
             ctx.token |> authed() |> get(ctx.path) |> json_response(200)

    assert ctx.token |> authed() |> delete("#{ctx.path}/light") |> json_response(200)
    assert ctx.token |> authed() |> delete("#{ctx.path}/light") |> json_response(404)
    assert build_conn() |> get(replaced["url"]) |> response(404)
  end

  test "refuses files that are not small square PNG or WebP", ctx do
    svg = ~s|<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>|
    too_big = png(512, 512, :binary.copy("x", 512 * 1024))
    cut_short = binary_part(png(512), 0, 30)

    for bytes <- [svg, png(512, 256), png(64), png(2048), too_big, cut_short, ""] do
      assert ctx |> put_art("light", bytes) |> json_response(422)
    end

    assert ctx |> put_art("sepia", png(512)) |> json_response(422)
    assert ctx.token |> authed() |> put("#{ctx.path}/light", %{}) |> json_response(422)

    assert ctx.token
           |> authed()
           |> put("/api/admin/trait_categories/0/artwork/light", %{"image" => upload(png(512))})
           |> json_response(404)
  end

  test "bad public URLs are not found", ctx do
    for path <- ["x/light/a", "#{ctx.category.id}/sepia/a", "#{ctx.category.id}/light/a"] do
      assert build_conn() |> get("/tag-category-artwork/#{path}") |> response(404)
    end
  end

  test "Builder text is set, limited, cleared, and hides a parent", ctx do
    topic =
      ctx.category |> insert_trait!("Lunch") |> survey_trait!("<p>What is <b>lunch</b>?</p>")

    child = insert_trait!(nil, "Soup", parent_trait_id: topic.id)
    me_file = Qlarius.TargetingFixtures.me_file_fixture()

    change = fn id, attrs ->
      ctx.token |> authed() |> patch("/api/admin/traits/#{id}", attrs)
    end

    prompt = fn ->
      me_file.id
      |> TagRecommendations.suggestions()
      |> Enum.find_value(&(&1.id == topic.id && &1.prompt))
    end

    assert prompt.() == "What is lunch?"

    assert %{"builder_headline" => "What's for lunch?", "builder_enabled" => true} =
             change.(topic.id, %{"builder_headline" => "What's for lunch?"}) |> json_response(200)

    assert prompt.() == "What's for lunch?"

    assert change.(topic.id, %{"builder_headline" => String.duplicate("a", 91)})
           |> json_response(422)

    assert %{"builder_headline" => nil} =
             change.(topic.id, %{"builder_headline" => nil}) |> json_response(200)

    assert prompt.() == "What is lunch?"

    assert %{"builder_enabled" => false} =
             change.(topic.id, %{"builder_enabled" => false}) |> json_response(200)

    assert prompt.() == nil

    change.(child.id, %{"builder_headline" => "Not for an answer"})
    assert Repo.reload!(child).builder_headline == nil
  end
end
