defmodule QlariusWeb.Admin.QaiGuidesLive do
  use QlariusWeb, :live_view

  import QlariusWeb.Components.MarketerUI

  alias Qlarius.Qai.{Guide, Guides}
  alias Qlarius.Qai.Guides.Syncer
  alias QlariusWeb.Components.{AdminSidebar, AdminTopbar}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Qai Guides & FAQ")
     |> assign(:search_query, "")
     |> assign(:audience_filter, "all")
     |> assign(:show_form, false)
     |> assign(:editing_guide, nil)
     |> assign(:form, to_form(Guides.change_guide(%Guide{})))
     |> assign(:preview_markdown, "")
     |> assign(:show_preview, false)
     |> load_guides()}
  end

  @impl true
  def handle_params(_params, _url, socket), do: {:noreply, socket}

  @impl true
  def handle_event("search", %{"search" => query}, socket) do
    {:noreply,
     socket
     |> assign(:search_query, query || "")
     |> load_guides()}
  end

  @impl true
  def handle_event("filter_audience", %{"audience" => audience}, socket) do
    {:noreply,
     socket
     |> assign(:audience_filter, audience)
     |> load_guides()}
  end

  @impl true
  def handle_event("new_guide", _params, socket) do
    changeset =
      Guides.change_guide(%Guide{audience: "public", published: true, display_order: 60})

    {:noreply,
     socket
     |> assign(:show_form, true)
     |> assign(:editing_guide, nil)
     |> assign(:form, to_form(changeset))
     |> assign(:preview_markdown, "")
     |> assign(:show_preview, false)}
  end

  @impl true
  def handle_event("edit_guide", %{"id" => id}, socket) do
    guide = Guides.get_guide!(id)
    changeset = Guides.change_guide(guide)

    {:noreply,
     socket
     |> assign(:show_form, true)
     |> assign(:editing_guide, guide)
     |> assign(:form, to_form(changeset))
     |> assign(:preview_markdown, guide.body_markdown || "")
     |> assign(:show_preview, false)}
  end

  @impl true
  def handle_event("cancel_form", _params, socket) do
    {:noreply, assign(socket, :show_form, false)}
  end

  @impl true
  def handle_event("toggle_preview", _params, socket) do
    {:noreply, assign(socket, :show_preview, !socket.assigns.show_preview)}
  end

  @impl true
  def handle_event("validate", %{"guide" => params}, socket) do
    base = socket.assigns.editing_guide || %Guide{}

    changeset =
      base
      |> Guides.change_guide(params)
      |> Map.put(:action, :validate)

    {:noreply,
     socket
     |> assign(:form, to_form(changeset))
     |> assign(:preview_markdown, params["body_markdown"] || "")}
  end

  @impl true
  def handle_event("save_guide", %{"guide" => params}, socket) do
    actor_opts = [
      actor_type: "admin_ui",
      actor_user_id: socket.assigns.current_scope.user.id
    ]

    result =
      case socket.assigns.editing_guide do
        nil -> Guides.create_guide(params, actor_opts)
        guide -> Guides.update_guide(guide, params, actor_opts)
      end

    case result do
      {:ok, guide} ->
        {:noreply,
         socket
         |> assign(:show_form, false)
         |> put_flash(:info, "Saved \"#{guide.title}\". Qai will use it immediately.")
         |> load_guides()}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  @impl true
  def handle_event("delete_guide", %{"id" => id}, socket) do
    guide = Guides.get_guide!(id)

    {:ok, _} =
      Guides.delete_guide(guide,
        actor_type: "admin_ui",
        actor_user_id: socket.assigns.current_scope.user.id
      )

    {:noreply,
     socket
     |> put_flash(:info, "Deleted \"#{guide.title}\".")
     |> load_guides()}
  end

  @impl true
  def handle_event("sync_public_guide", _params, socket) do
    flash =
      case Syncer.sync_from_public_url(
             actor_type: "admin_ui",
             actor_user_id: socket.assigns.current_scope.user.id
           ) do
        {:ok, :not_configured} ->
          {:info, "No QAI_PUBLIC_GUIDES_URL is configured yet — nothing to sync."}

        {:ok, {:skipped, reason}} ->
          {:info, "Public URL skipped (#{inspect(reason)}). Existing guides were left untouched."}

        {:ok, :unchanged, _guide} ->
          {:info, "Public guide is already up to date (content unchanged)."}

        {:ok, :updated, guide} ->
          {:info,
           "Synced \"#{guide.title}\" from #{guide.source_url} as a Draft — review and publish when ready."}

        {:error, _reason} ->
          {:error, "Could not save synced guide digest."}
      end

    {kind, msg} = flash

    {:noreply,
     socket
     |> put_flash(kind, msg)
     |> load_guides()}
  end

  defp load_guides(socket) do
    audience =
      case socket.assigns.audience_filter do
        "public" -> "public"
        "qai_only" -> "qai_only"
        _ -> nil
      end

    guides = Guides.list_guides(search: socket.assigns.search_query, audience: audience)

    assign(socket,
      guides: guides,
      total_count: length(guides),
      public_guides_url: Guides.public_guides_url()
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.admin {assigns}>
      <div class="flex h-screen">
        <AdminSidebar.sidebar current_user={@current_scope.user} current_path={@current_path} />

        <div class="flex min-w-0 grow flex-col">
          <AdminTopbar.topbar current_user={@current_scope.user} />

          <div class="overflow-auto">
            <.page class="max-w-6xl">
              <.page_header
                title="Qai Guides & FAQ"
                count={@total_count}
                subtitle="Coaching playbook and reference guides used by Qai in real time. External public URL is controlled by the QAI_PUBLIC_GUIDES_URL Global Variable."
              >
                <:actions>
                  <.link
                    :if={@public_guides_url}
                    href={String.replace(@public_guides_url, "{slug}", "")}
                    target="_blank"
                    class="btn btn-ghost btn-sm"
                  >
                    <.icon name="hero-arrow-top-right-on-square" class="size-4" /> Public docs
                  </.link>
                  <button
                    :if={@public_guides_url}
                    type="button"
                    phx-click="sync_public_guide"
                    class="btn btn-outline btn-sm"
                    phx-disable-with="Syncing..."
                  >
                    <.icon name="hero-arrow-path" class="size-4" /> Sync public URL
                  </button>
                  <.link
                    :if={!@public_guides_url}
                    navigate={~p"/admin/global_variables"}
                    class="btn btn-ghost btn-sm text-base-content/70"
                    title="Set QAI_PUBLIC_GUIDES_URL when your public qadabra.co doc is live"
                  >
                    <.icon name="hero-link" class="size-4" /> Set QAI_PUBLIC_GUIDES_URL
                  </.link>
                  <button type="button" phx-click="new_guide" class="btn btn-primary btn-sm">
                    <.icon name="hero-plus" class="size-4" /> New guide
                  </button>
                </:actions>
              </.page_header>

              <div class="mb-4 flex flex-wrap items-center justify-between gap-3">
                <.form for={%{}} phx-change="search" class="w-full sm:max-w-sm">
                  <label class="input w-full">
                    <.icon name="hero-magnifying-glass" class="size-4 text-base-content/50" />
                    <input
                      type="text"
                      name="search"
                      placeholder="Search title, slug, or summary"
                      value={@search_query}
                      phx-debounce="250"
                      autocomplete="off"
                      class="grow"
                    />
                  </label>
                </.form>

                <div class="join">
                  <button
                    type="button"
                    phx-click="filter_audience"
                    phx-value-audience="all"
                    class={["btn btn-sm join-item", @audience_filter == "all" && "btn-active"]}
                  >
                    All
                  </button>
                  <button
                    type="button"
                    phx-click="filter_audience"
                    phx-value-audience="public"
                    class={["btn btn-sm join-item", @audience_filter == "public" && "btn-active"]}
                  >
                    Public FAQ + Qai
                  </button>
                  <button
                    type="button"
                    phx-click="filter_audience"
                    phx-value-audience="qai_only"
                    class={["btn btn-sm join-item", @audience_filter == "qai_only" && "btn-active"]}
                  >
                    Qai-only rules
                  </button>
                </div>
              </div>

              <.panel flush>
                <.empty_state
                  :if={@guides == []}
                  icon="hero-book-open"
                  title="No guides found"
                >
                  Create a guide to coach Qai and publish consumer FAQ docs.
                </.empty_state>

                <.data_table
                  :if={@guides != []}
                  id="qai-guides-table"
                  rows={@guides}
                  row_id={&"guide-#{&1.id}"}
                >
                  <:col :let={guide} label="Guide">
                    <div class="font-semibold">{guide.title}</div>
                    <div class="mt-0.5 text-xs text-base-content/60">
                      <span class="font-mono">{guide.slug}</span>
                      <span :if={guide.summary != ""}> ·     {guide.summary}</span>
                      <span :if={guide.last_synced_at} class="ml-1 badge badge-ghost badge-xs">
                        Synced {Calendar.strftime(guide.last_synced_at, "%b %-d, %Y")}
                      </span>
                    </div>
                  </:col>
                  <:col :let={guide} label="Audience">
                    <div class="flex flex-wrap gap-1.5">
                      <span
                        :if={guide.audience == "public"}
                        class="badge badge-info badge-soft badge-sm"
                      >
                        Public FAQ + Qai
                      </span>
                      <span
                        :if={guide.audience == "qai_only"}
                        class="badge badge-secondary badge-soft badge-sm"
                      >
                        Qai-only
                      </span>
                      <span
                        :if={guide.always_in_prompt}
                        class="badge badge-warning badge-soft badge-sm"
                        title="Injected directly into Qai's system prompt on every turn"
                      >
                        Always in prompt
                      </span>
                    </div>
                  </:col>
                  <:col :let={guide} label="Status">
                    <span :if={guide.published} class="badge badge-success badge-soft badge-sm">
                      Published
                    </span>
                    <span :if={!guide.published} class="badge badge-ghost badge-sm">
                      Draft
                    </span>
                  </:col>
                  <:col :let={guide} label="Order">
                    <span class="text-sm text-base-content/70">{guide.display_order}</span>
                  </:col>
                  <:action :let={guide}>
                    <div class="flex items-center justify-end gap-1">
                      <.link
                        :if={url = Guides.public_guide_url(guide)}
                        href={url}
                        target="_blank"
                        class="btn btn-ghost btn-xs"
                        title="Open external public guide"
                      >
                        <.icon name="hero-arrow-top-right-on-square" class="size-3.5" />
                      </.link>
                      <button
                        type="button"
                        phx-click="edit_guide"
                        phx-value-id={guide.id}
                        class="btn btn-ghost btn-xs"
                      >
                        Edit
                      </button>
                      <button
                        type="button"
                        phx-click="delete_guide"
                        phx-value-id={guide.id}
                        data-confirm={"Delete \"#{guide.title}\"? This removes it from Qai."}
                        class="btn btn-ghost btn-xs text-error"
                      >
                        Delete
                      </button>
                    </div>
                  </:action>
                </.data_table>
              </.panel>
            </.page>
          </div>
        </div>
      </div>

      <div :if={@show_form} class="modal modal-open" role="dialog" aria-modal="true">
        <div class="modal-box max-w-4xl">
          <div class="flex items-center justify-between gap-4 border-b border-base-300 pb-3">
            <h3 class="text-lg font-semibold">
              {if @editing_guide, do: "Edit guide", else: "New guide"}
            </h3>
            <button type="button" phx-click="cancel_form" class="btn btn-ghost btn-sm btn-circle">
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <.form
            for={@form}
            id="qai-guide-form"
            phx-change="validate"
            phx-submit="save_guide"
            class="mt-4 space-y-4"
          >
            <div class="grid gap-4 sm:grid-cols-2">
              <div>
                <.input field={@form[:title]} type="text" label="Title" required />
              </div>
              <div>
                <.input
                  field={@form[:slug]}
                  type="text"
                  label="Slug (used by Qai tool and optional {slug} URL placeholder)"
                  placeholder="auto-generated-from-title"
                />
              </div>
            </div>

            <div>
              <.input
                field={@form[:summary]}
                type="text"
                label="Short summary (shown in Qai's topic index)"
                placeholder="One crisp sentence explaining what this guide covers."
              />
            </div>

            <div class="grid gap-4 sm:grid-cols-4">
              <div>
                <.input
                  field={@form[:audience]}
                  type="select"
                  label="Audience"
                  options={[{"Public FAQ + Qai", "public"}, {"Qai-only rules", "qai_only"}]}
                />
              </div>
              <div>
                <.input field={@form[:display_order]} type="number" label="Display order" />
              </div>
              <div class="flex items-end pb-2">
                <.input field={@form[:published]} type="checkbox" label="Published" />
              </div>
              <div class="flex items-end pb-2">
                <.input
                  field={@form[:always_in_prompt]}
                  type="checkbox"
                  label="Always in Qai prompt"
                />
              </div>
            </div>

            <p class="text-xs text-base-content/65">
              Keep <strong>Always in Qai prompt</strong>
              checked only for short, high-priority coaching rules you want enforced on every single turn. Longer FAQ guides work best on-demand via Qai's
              <code>get_qadabra_guide</code>
              tool.
            </p>

            <div>
              <div class="mb-1.5 flex items-center justify-between">
                <label class="text-sm font-medium">Body (Markdown)</label>
                <button
                  type="button"
                  phx-click="toggle_preview"
                  class="btn btn-ghost btn-xs"
                >
                  {if @show_preview, do: "Back to editor", else: "Preview rendered Markdown"}
                </button>
              </div>

              <%= if @show_preview do %>
                <input type="hidden" name="guide[body_markdown]" value={@preview_markdown} />
                <div class="prose prose-sm max-w-none rounded-xl border border-base-300 bg-base-200/40 p-4 min-h-64">
                  {Guides.render_markdown(@preview_markdown)}
                </div>
              <% else %>
                <.input
                  field={@form[:body_markdown]}
                  type="textarea"
                  rows="12"
                  class="textarea textarea-bordered w-full font-mono text-sm leading-relaxed"
                  required
                />
              <% end %>
            </div>

            <div class="modal-action border-t border-base-300 pt-4">
              <button type="button" phx-click="cancel_form" class="btn btn-ghost">
                Cancel
              </button>
              <button type="submit" class="btn btn-primary">
                Save guide
              </button>
            </div>
          </.form>
        </div>
        <div class="modal-backdrop" phx-click="cancel_form"></div>
      </div>
    </Layouts.admin>
    """
  end
end
