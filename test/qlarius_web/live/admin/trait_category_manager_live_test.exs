defmodule QlariusWeb.Admin.TraitCategoryManagerLiveTest do
  use QlariusWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts.User
  alias Qlarius.Repo
  alias Qlarius.YouData.CategoryArtwork

  setup %{conn: conn} do
    admin =
      %User{}
      |> User.registration_changeset(%{"alias" => "art-#{System.unique_integer([:positive])}"})
      |> Ecto.Changeset.put_change(:role, "admin")
      |> Repo.insert!()

    category = insert_category!("Food")
    %{conn: log_in_user(conn, admin), category: category}
  end

  defp png(side, height \\ nil, filler \\ "") do
    <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", side::32, height || side::32, 8, 6, 0, 0, 0>> <>
      filler <> <<0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>
  end

  defp edit!(ctx) do
    {:ok, view, _html} = live(ctx.conn, ~p"/admin/trait_categories/#{ctx.category.id}/edit")
    view
  end

  defp choose(view, theme, bytes, name \\ "art.png") do
    form = "#artwork-#{theme}-form"
    file = %{name: name, content: bytes, type: "image/png"}
    input = file_input(view, form, String.to_existing_atom(theme), [file])
    result = render_upload(input, name)
    view |> element(form) |> render_change(%{"theme" => theme})
    result
  end

  defp save(view, theme), do: view |> element("#artwork-#{theme}-form") |> render_submit()
  defp stored(ctx), do: Map.get(CategoryArtwork.urls([ctx.category.id]), ctx.category.id, %{})

  test "one image is previewed, saved, listed, replaced and removed", ctx do
    {:ok, index, _} = live(ctx.conn, ~p"/admin/trait_categories")
    assert has_element?(index, "#trait-categories-table", "None")

    view = edit!(ctx)
    assert has_element?(view, "#artwork-coverage", "One image is enough")
    choose(view, "light", png(512))
    assert has_element?(view, "#artwork-light-preview .bg-white")
    assert has_element?(view, "#artwork-light-preview [class*='141416']")
    assert stored(ctx) == %{}

    save(view, "light")
    assert %{"light" => first} = stored(ctx)
    assert has_element?(view, "#artwork-light-preview img[src='#{first}']")
    assert has_element?(view, "#artwork-coverage", "light image is used for both")

    {:ok, index, _} = live(ctx.conn, ~p"/admin/trait_categories")
    assert has_element?(index, "#trait-categories-table img[src='#{first}']")

    choose(view, "light", png(256))
    assert has_element?(view, "#artwork-light-save", "Replace image")
    save(view, "light")
    assert %{"light" => second} = stored(ctx)
    assert second != first

    view |> element("#artwork-light-remove") |> render_click()
    assert stored(ctx) == %{}
  end

  test "with both themes stored, each is previewed on its own background", ctx do
    view = edit!(ctx)

    for {theme, side} <- [{"light", 512}, {"dark", 256}] do
      choose(view, theme, png(side))
      save(view, theme)
    end

    assert has_element?(view, "#artwork-coverage", "Each theme has its own image")
    refute has_element?(view, "#artwork-dark-preview .bg-white")
    refute has_element?(view, "#artwork-light-preview [class*='141416']")
  end

  test "refused files say why and keep the current image", ctx do
    {:ok, _} = CategoryArtwork.put(ctx.category, "light", png(512))
    before = stored(ctx)
    view = edit!(ctx)

    choose(view, "light", png(512, 256))
    save(view, "light")
    assert has_element?(view, "#artwork-light-form [role=alert]", "Image must be square.")

    choose(view, "light", "<svg/>")
    save(view, "light")
    assert has_element?(view, "#artwork-light-form [role=alert]", "must be a PNG or WebP file.")

    choose(view, "light", png(512, 512, :binary.copy("x", 512 * 1024)))
    assert has_element?(view, "#artwork-light-form [role=alert]", "512 KB or smaller")
    assert has_element?(view, "#artwork-light-save[disabled]")
    view |> element("#artwork-light-cancel") |> render_click()
    refute has_element?(view, "#artwork-light-form [role=alert]")

    save(view, "light")
    assert has_element?(view, "#artwork-light-form [role=alert]", "Choose an image first.")
    assert stored(ctx) == before
  end

  test "saving artwork keeps an unsaved name", ctx do
    view = edit!(ctx)
    params = %{"trait_category" => %{"name" => "Food and drink", "display_order" => "1"}}
    view |> form("#trait-category-form", params) |> render_change()
    choose(view, "light", png(512))
    save(view, "light")
    assert has_element?(view, "#trait-category-form input[value='Food and drink']")
  end

  test "a new category has no artwork panel until it is saved", ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/admin/trait_categories/new")
    refute has_element?(view, "#category-artwork")
  end
end
