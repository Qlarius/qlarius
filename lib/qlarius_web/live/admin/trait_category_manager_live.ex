defmodule QlariusWeb.Admin.TraitCategoryManagerLive do
  use QlariusWeb, :live_view

  import QlariusWeb.Components.GuidedBuilder, only: [category_art: 1]
  import QlariusWeb.Components.MarketerUI

  alias QlariusWeb.Components.{AdminSidebar, AdminTopbar}
  alias Qlarius.YouData.{CategoryArtwork, TraitCategories}
  alias Qlarius.YouData.Traits.TraitCategory

  @uploads_by_theme %{"light" => :light, "dark" => :dark}

  def render(assigns) do
    ~H"""
    <Layouts.admin {assigns}>
      <div class="flex h-screen">
        <AdminSidebar.sidebar current_user={@current_scope.user} current_path={@current_path} />

        <div class="flex min-w-0 grow flex-col">
          <AdminTopbar.topbar current_user={@current_scope.user} />

          <div class="overflow-auto">
            <%= case @live_action do %>
              <% :index -> %>
                <.index_view trait_categories={@trait_categories} artwork={@artwork} />
              <% action when action in [:new, :edit] -> %>
                <.page class="max-w-3xl">
                  <.page_header
                    title={if action == :new, do: "New trait category", else: "Edit trait category"}
                    subtitle={
                      if action == :new,
                        do: "Create a new trait category.",
                        else: @trait_category.name
                    }
                    back_to={~p"/admin/trait_categories"}
                    back_label="Trait categories"
                  />
                  {render_form(assigns)}
                  <.artwork_panel
                    :if={action == :edit}
                    artwork={@artwork}
                    errors={@artwork_errors}
                    uploads={@uploads}
                  />
                </.page>
            <% end %>
          </div>
        </div>
      </div>
    </Layouts.admin>
    """
  end

  attr :trait_categories, :list, required: true
  attr :artwork, :map, required: true

  defp index_view(assigns) do
    ~H"""
    <.page>
      <.page_header
        title="Trait categories"
        count={length(@trait_categories)}
        subtitle="Groups that organize traits. Display order controls where each group appears."
      >
        <:actions>
          <.link patch={~p"/admin/trait_categories/new"} class="btn btn-primary btn-sm">
            <.icon name="hero-plus" class="size-4" /> New trait category
          </.link>
        </:actions>
      </.page_header>

      <.panel flush>
        <.empty_state :if={@trait_categories == []} icon="hero-tag" title="No trait categories yet">
          Create a trait category to start grouping traits.
          <:action>
            <.link patch={~p"/admin/trait_categories/new"} class="btn btn-primary btn-sm">
              <.icon name="hero-plus" class="size-4" /> New trait category
            </.link>
          </:action>
        </.empty_state>

        <.data_table
          :if={@trait_categories != []}
          id="trait-categories-table"
          rows={@trait_categories}
        >
          <:col :let={category} label="Category">
            <.link
              patch={~p"/admin/trait_categories/#{category}/edit"}
              class="font-semibold hover:underline"
            >
              {category.name}
            </.link>
            <p class="text-xs text-base-content/50">#{category.id}</p>
          </:col>
          <:col :let={category} label="Artwork">
            <.category_art
              :if={@artwork[category.id]}
              art={@artwork[category.id]}
              class="block size-10"
            />
            <span class={
              if @artwork[category.id], do: "sr-only", else: "text-sm text-base-content/50"
            }>
              {if @artwork[category.id], do: "Added", else: "None"}
            </span>
          </:col>
          <:col :let={category} label="Display order">
            <.chip>{category.display_order}</.chip>
          </:col>
          <:col :let={category} label="Traits">
            {Map.get(category, :trait_count, 0)}
          </:col>
          <:action :let={category}>
            <.icon_button
              icon="hero-pencil-square"
              label="Edit"
              patch={~p"/admin/trait_categories/#{category}/edit"}
            />
          </:action>
          <:action :let={category}>
            <%= if Map.get(category, :trait_count, 0) == 0 do %>
              <.icon_button
                icon="hero-trash"
                label="Delete"
                tone="error"
                phx-click="delete"
                phx-value-id={category.id}
                data-confirm="Are you sure you want to delete this trait category?"
              />
            <% else %>
              <.disabled_delete_button title="Cannot delete category with associated traits" />
            <% end %>
          </:action>
        </.data_table>
      </.panel>
    </.page>
    """
  end

  attr :title, :string, required: true

  defp disabled_delete_button(assigns) do
    ~H"""
    <span class="inline-flex" title={@title}>
      <button
        type="button"
        class="btn btn-ghost btn-sm btn-square"
        disabled
        aria-label={@title}
      >
        <.icon name="hero-trash" class="size-4" />
      </button>
    </span>
    """
  end

  defp render_form(assigns) do
    ~H"""
    <.form
      :let={f}
      for={@form}
      id="trait-category-form"
      phx-change="validate"
      phx-submit="save"
    >
      <.panel>
        <div class="grid gap-4 sm:grid-cols-[minmax(0,1fr)_10rem]">
          <.input field={f[:name]} type="text" label="Category name" required />
          <.input field={f[:display_order]} type="number" label="Display order" required />
        </div>
        <:footer>
          <.link patch={~p"/admin/trait_categories"} class="btn btn-ghost">Cancel</.link>
          <.button variant="primary" phx-disable-with="Saving...">Save trait category</.button>
        </:footer>
      </.panel>
    </.form>
    """
  end

  attr :artwork, :map, required: true
  attr :errors, :map, required: true
  attr :uploads, :map, required: true

  defp artwork_panel(assigns) do
    {min, max} = CategoryArtwork.side_limits()

    assigns =
      assign(assigns,
        limits:
          "Square PNG or WebP, #{min} to #{max} px, up to #{div(CategoryArtwork.max_bytes(), 1024)} KB.",
        slots: for(theme <- CategoryArtwork.themes(), do: {theme, @uploads_by_theme[theme]})
      )

    ~H"""
    <.panel
      id="category-artwork"
      class="mt-6"
      title="Artwork"
      description={"Shown on this category's cards in Builder. #{@limits}"}
    >
      <p id="artwork-coverage" class="text-sm text-base-content/70">{coverage(@artwork)}</p>
      <div class="grid gap-6 sm:grid-cols-2">
        <.artwork_slot
          :for={{theme, name} <- @slots}
          theme={theme}
          url={@artwork[theme]}
          alone?={alone?(theme, @artwork, @uploads)}
          upload={@uploads[name]}
          error={@errors[theme]}
        />
      </div>
    </.panel>
    """
  end

  attr :theme, :string, required: true
  attr :url, :string, default: nil
  attr :alone?, :boolean, required: true
  attr :upload, :any, required: true
  attr :error, :string, default: nil

  defp artwork_slot(assigns) do
    assigns =
      assign(assigns,
        entry: List.first(assigns.upload.entries),
        grounds: if(assigns.alone?, do: CategoryArtwork.themes(), else: [assigns.theme])
      )

    ~H"""
    <form
      id={"artwork-#{@theme}-form"}
      phx-change="validate_artwork"
      phx-submit="save_artwork"
      class="min-w-0 space-y-3"
    >
      <input type="hidden" name="theme" value={@theme} />
      <div class="flex min-h-8 items-center justify-between gap-2">
        <h3 class="text-sm font-semibold">{if @theme == "light", do: "Light", else: "Dark"}</h3>
        <button
          :if={@url && !@entry}
          id={"artwork-#{@theme}-remove"}
          type="button"
          class="btn btn-ghost btn-sm text-error"
          phx-click="remove_artwork"
          phx-value-theme={@theme}
          data-confirm={"Remove the #{@theme} image?"}
        >
          Remove
        </button>
      </div>

      <div :if={@entry || @url} id={"artwork-#{@theme}-preview"} class="flex flex-wrap gap-2">
        <div
          :for={ground <- @grounds}
          class={[
            "flex items-center gap-4 rounded-xl border border-base-300 p-3",
            if(ground == "light", do: "bg-white", else: "bg-[#141416]")
          ]}
        >
          <%= for {size, class} <- [{64, "size-16"}, {48, "size-12"}] do %>
            <.live_img_preview
              :if={@entry}
              id={"artwork-#{@entry.ref}-#{@theme}-#{ground}-#{size}"}
              entry={@entry}
              class={[class, "object-contain"]}
              alt={"New #{@theme} image at #{size} px on #{ground}"}
            />
            <img
              :if={!@entry}
              src={@url}
              class={[class, "object-contain"]}
              alt={"#{@theme} image at #{size} px on #{ground}"}
            />
          <% end %>
        </div>
      </div>
      <p :if={!@entry && !@url} class="text-sm text-base-content/50">No image yet.</p>

      <label class="block">
        <span class="sr-only">Choose the {@theme} image</span>
        <.live_file_input upload={@upload} class="file-input file-input-bordered w-full" />
      </label>

      <p
        :for={message <- messages(@upload, @entry, @error)}
        role="alert"
        class="text-sm text-error"
      >
        {message}
      </p>

      <div :if={@entry} class="flex items-center gap-2">
        <button
          id={"artwork-#{@theme}-save"}
          type="submit"
          class="btn btn-primary btn-sm"
          disabled={!@entry.valid?}
          phx-disable-with="Saving..."
        >
          {if @url, do: "Replace image", else: "Save image"}
        </button>
        <button
          id={"artwork-#{@theme}-cancel"}
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click="cancel_artwork"
          phx-value-theme={@theme}
        >
          Cancel
        </button>
      </div>
    </form>
    """
  end

  defp coverage(%{"light" => _, "dark" => _}), do: "Each theme has its own image."
  defp coverage(%{"light" => _}), do: "The light image is used for both themes."
  defp coverage(%{"dark" => _}), do: "The dark image is used for both themes."
  defp coverage(_none), do: "One image is enough: it is used for both themes."

  # An image with no partner is seen on both backgrounds, so preview it on both.
  defp alone?(theme, artwork, uploads) do
    other = if theme == "light", do: "dark", else: "light"
    artwork[other] == nil and uploads[@uploads_by_theme[other]].entries == []
  end

  defp messages(upload, entry, error) do
    problems = upload_errors(upload) ++ if(entry, do: upload_errors(upload, entry), else: [])
    List.wrap(error) ++ Enum.map(problems, &upload_message/1)
  end

  defp upload_message(:too_large),
    do: "Image must be #{div(CategoryArtwork.max_bytes(), 1024)} KB or smaller."

  defp upload_message(:not_accepted), do: "Image must be a PNG or WebP file."
  defp upload_message(:too_many_files), do: "Choose one image."
  defp upload_message(_other), do: "The upload didn't finish. Please try again."

  def mount(_params, _session, socket) do
    options = [
      accept: ~w(.png .webp),
      max_entries: 1,
      max_file_size: CategoryArtwork.max_bytes()
    ]

    {:ok, socket |> allow_upload(:light, options) |> allow_upload(:dark, options)}
  end

  def handle_params(params, _uri, socket) do
    socket =
      @uploads_by_theme
      |> Map.values()
      |> Enum.reduce(socket, &cancel_entries(&2, &1))
      |> assign(:artwork_errors, %{})

    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :index, _params) do
    scope = socket.assigns.current_scope
    trait_categories = TraitCategories.list_trait_categories(scope)

    socket
    |> assign(:page_title, "Trait Categories")
    |> assign(:trait_categories, trait_categories)
    |> assign(:artwork, trait_categories |> Enum.map(& &1.id) |> CategoryArtwork.urls())
  end

  defp apply_action(socket, :new, _params) do
    scope = socket.assigns.current_scope
    trait_category = %TraitCategory{}
    changeset = TraitCategories.change_trait_category(scope, trait_category)

    socket
    |> assign(:page_title, "New Trait Category")
    |> assign(:trait_category, trait_category)
    |> assign(:changeset, changeset)
    |> assign(:form, to_form(changeset))
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    scope = socket.assigns.current_scope
    trait_category = TraitCategories.get_trait_category!(scope, id)
    changeset = TraitCategories.change_trait_category(scope, trait_category)

    socket
    |> assign(:page_title, "Edit Trait Category")
    |> assign(:trait_category, trait_category)
    |> assign_artwork()
    |> assign(:changeset, changeset)
    |> assign(:form, to_form(changeset))
  end

  def handle_event("validate", %{"trait_category" => attrs}, socket) do
    scope = socket.assigns.current_scope

    changeset =
      TraitCategories.change_trait_category(scope, socket.assigns.trait_category, attrs)
      |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> assign(:changeset, changeset)
     |> assign(:form, to_form(changeset))}
  end

  def handle_event("save", %{"trait_category" => attrs}, socket) do
    save_trait_category(socket, socket.assigns.live_action, attrs)
  end

  def handle_event("validate_artwork", %{"theme" => theme}, socket) do
    {:noreply, artwork_error(socket, theme, nil)}
  end

  def handle_event("save_artwork", %{"theme" => theme}, socket)
      when is_map_key(@uploads_by_theme, theme) do
    name = @uploads_by_theme[theme]

    case uploaded_entries(socket, name) do
      {[_entry], []} ->
        [result] =
          consume_uploaded_entries(socket, name, fn %{path: path}, _entry ->
            {:ok, CategoryArtwork.put(socket.assigns.trait_category, theme, File.read!(path))}
          end)

        {:noreply, artwork_saved(socket, theme, result)}

      _none ->
        {:noreply, artwork_error(socket, theme, "Choose an image first.")}
    end
  end

  def handle_event("cancel_artwork", %{"theme" => theme}, socket)
      when is_map_key(@uploads_by_theme, theme) do
    {:noreply, socket |> cancel_entries(@uploads_by_theme[theme]) |> artwork_error(theme, nil)}
  end

  def handle_event("remove_artwork", %{"theme" => theme}, socket) do
    CategoryArtwork.delete(socket.assigns.trait_category.id, theme)
    {:noreply, socket |> assign_artwork() |> put_flash(:info, "Image removed.")}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    trait_category = TraitCategories.get_trait_category!(scope, id)

    case TraitCategories.delete_trait_category(scope, trait_category) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Trait category deleted successfully.")
         |> push_navigate(to: ~p"/admin/trait_categories")}

      {:error, :has_traits} ->
        {:noreply,
         socket
         |> put_flash(:error, "Cannot delete category with associated traits.")
         |> push_navigate(to: ~p"/admin/trait_categories")}
    end
  end

  defp artwork_saved(socket, theme, {:ok, _artwork}) do
    socket |> assign_artwork() |> artwork_error(theme, nil) |> put_flash(:info, "Image saved.")
  end

  defp artwork_saved(socket, theme, {:error, message}) when is_binary(message),
    do: artwork_error(socket, theme, String.replace_prefix(message, "image", "Image") <> ".")

  defp artwork_saved(socket, theme, {:error, _changeset}),
    do: artwork_error(socket, theme, "The image could not be saved. Please try again.")

  defp artwork_error(socket, theme, message),
    do: update(socket, :artwork_errors, &Map.put(&1, theme, message))

  defp assign_artwork(socket) do
    id = socket.assigns.trait_category.id
    assign(socket, :artwork, Map.get(CategoryArtwork.urls([id]), id, %{}))
  end

  defp cancel_entries(socket, name) do
    Enum.reduce(socket.assigns.uploads[name].entries, socket, &cancel_upload(&2, name, &1.ref))
  end

  defp save_trait_category(socket, :new, attrs) do
    scope = socket.assigns.current_scope

    case TraitCategories.create_trait_category(scope, attrs) do
      {:ok, _trait_category} ->
        {:noreply,
         socket
         |> put_flash(:info, "Trait category created successfully.")
         |> push_navigate(to: ~p"/admin/trait_categories")}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:changeset, changeset)
         |> assign(:form, to_form(changeset))}
    end
  end

  defp save_trait_category(socket, :edit, attrs) do
    scope = socket.assigns.current_scope

    case TraitCategories.update_trait_category(scope, socket.assigns.trait_category, attrs) do
      {:ok, _trait_category} ->
        {:noreply,
         socket
         |> put_flash(:info, "Trait category updated successfully.")
         |> push_navigate(to: ~p"/admin/trait_categories")}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:changeset, changeset)
         |> assign(:form, to_form(changeset))}
    end
  end
end
