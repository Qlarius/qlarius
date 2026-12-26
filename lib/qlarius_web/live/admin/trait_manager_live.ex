defmodule QlariusWeb.Admin.TraitManagerLive do
  use QlariusWeb, :live_view

  import QlariusWeb.Components.MarketerUI

  alias QlariusWeb.Components.{AdminSidebar, AdminTopbar}
  alias Qlarius.YouData.TraitManager
  alias Qlarius.YouData.TraitRelationships
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.YouData.Surveys.{SurveyQuestion, SurveyAnswer}

  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(:page_title, "Trait Manager")
     |> assign(:search_query, "")
     |> assign(:parent_traits, TraitManager.list_parent_traits(scope, ""))
     |> assign(:trait_categories, TraitManager.list_trait_categories(scope))
     |> assign(:selected_parent_trait, nil)
     |> assign(:editor_mode, nil)
     |> assign(:editing_item, nil)
     |> assign(:form, nil)
     |> assign(:batch_traits_text, "")
     |> assign(:can_delete_parent, false)
     |> assign(:trait_relationships, [])
     |> assign(:exclusive_child_ids, MapSet.new())
     |> assign(:relationship_matches, [])
     |> assign(:relationship_query, "")}
  end

  def handle_event("search", %{"search" => search_query}, socket) do
    scope = socket.assigns.current_scope

    {:noreply,
     socket
     |> assign(:search_query, search_query)
     |> assign(:parent_traits, TraitManager.list_parent_traits(scope, search_query))}
  end

  def handle_event("clear_search", _params, socket) do
    scope = socket.assigns.current_scope

    {:noreply,
     socket
     |> assign(:search_query, "")
     |> assign(:parent_traits, TraitManager.list_parent_traits(scope, ""))}
  end

  def handle_event("select_parent", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    parent_trait = TraitManager.get_parent_trait_with_details(scope, id)

    {:noreply,
     socket
     |> assign(:selected_parent_trait, parent_trait)
     |> assign_relationships(parent_trait.id)
     |> assign(:relationship_query, "")
     |> assign(:relationship_matches, [])
     |> assign(:editor_mode, nil)
     |> assign(:editing_item, nil)
     |> assign(:form, nil)}
  end

  def handle_event("new_parent_trait", _params, socket) do
    changeset = Trait.changeset(%Trait{}, %{})

    {:noreply,
     socket
     |> assign(:editor_mode, :new_parent)
     |> assign(:editing_item, nil)
     |> assign(:form, to_form(changeset))}
  end

  def handle_event("add_skip_answer", _params, socket) do
    scope = socket.assigns.current_scope
    parent = socket.assigns.selected_parent_trait

    cond do
      is_nil(parent) or parent.skip_exempt ->
        {:noreply, socket}

      true ->
        case TraitManager.ensure_skipped_child(scope, parent) do
          {:ok, %Trait{}} ->
            {:noreply,
             socket
             |> put_flash(:info, "Skip answer added.")
             |> assign(
               :selected_parent_trait,
               TraitManager.get_parent_trait_with_details(scope, parent.id)
             )}

          {:ok, nil} ->
            {:noreply, put_flash(socket, :info, "This parent already has a skip answer.")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not add a skip answer.")}
        end
    end
  end

  def handle_event("edit_parent_trait", _params, socket) do
    parent_trait = socket.assigns.selected_parent_trait
    changeset = Trait.changeset(parent_trait, %{})

    can_delete = TraitManager.can_delete_trait?(parent_trait)

    {:noreply,
     socket
     |> assign(:editor_mode, :edit_parent)
     |> assign(:editing_item, parent_trait)
     |> assign(:can_delete_parent, can_delete)
     |> assign(:form, to_form(changeset))}
  end

  def handle_event("save_parent_trait", %{"trait" => trait_params}, socket) do
    scope = socket.assigns.current_scope

    result =
      case socket.assigns.editor_mode do
        :new_parent ->
          TraitManager.create_parent_trait(scope, trait_params)

        :edit_parent ->
          TraitManager.update_parent_trait(scope, socket.assigns.editing_item, trait_params)
      end

    case result do
      {:ok, trait} ->
        {:noreply,
         socket
         |> put_flash(:info, "Parent trait saved successfully.")
         |> assign(
           :parent_traits,
           TraitManager.list_parent_traits(scope, socket.assigns.search_query)
         )
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, trait.id)
         )
         |> assign(:editor_mode, nil)
         |> assign(:form, nil)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete_parent_trait", _params, socket) do
    scope = socket.assigns.current_scope
    parent_trait = socket.assigns.selected_parent_trait

    case TraitManager.delete_parent_trait(scope, parent_trait) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Parent trait and children deleted successfully.")
         |> assign(
           :parent_traits,
           TraitManager.list_parent_traits(scope, socket.assigns.search_query)
         )
         |> assign(:selected_parent_trait, nil)
         |> assign(:trait_relationships, [])
         |> assign(:editor_mode, nil)}

      {:error, :has_associations} ->
        {:noreply,
         socket
         |> put_flash(:error, "Cannot delete trait with active associations (tags or groups).")}
    end
  end

  def handle_event("search_relationship_traits", %{"q" => query}, socket) do
    {:noreply,
     socket
     |> assign(:relationship_query, query)
     |> assign(:relationship_matches, TraitRelationships.search(query))}
  end

  def handle_event("add_trait_relationship", params, socket) do
    parent = socket.assigns.selected_parent_trait

    attrs = %{
      "trait_id" => params["trait_id"],
      "related_trait_id" => params["related_trait_id"],
      "kind" => params["kind"],
      "severity" => params["severity"],
      "note" => params["note"]
    }

    case TraitRelationships.create(attrs) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Relationship added.")
         |> assign_relationships(parent.id)
         |> assign(:relationship_query, "")
         |> assign(:relationship_matches, [])}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, relationship_error(changeset))}
    end
  end

  def handle_event("remove_trait_relationship", %{"id" => id} = params, socket) do
    case TraitRelationships.get(id) do
      nil ->
        {:noreply, socket}

      relationship ->
        case TraitRelationships.delete(relationship,
               make_unconditional: params["unconditional"] == "true"
             ) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:info, "Relationship removed.")
             |> assign_relationships(socket.assigns.selected_parent_trait.id)}

          {:error, changeset} ->
            {:noreply, put_flash(socket, :error, relationship_error(changeset))}
        end
    end
  end

  def handle_event("new_child_traits", _params, socket) do
    {:noreply,
     socket
     |> assign(:editor_mode, :new_children)
     |> assign(:batch_traits_text, "")}
  end

  def handle_event("save_child_traits", %{"traits_text" => traits_text}, socket) do
    scope = socket.assigns.current_scope
    parent_trait = socket.assigns.selected_parent_trait

    {:ok, %{created: created, failed: failed}} =
      TraitManager.batch_create_child_traits(scope, parent_trait, traits_text)

    message =
      if failed > 0 do
        "#{created} child traits created, #{failed} failed."
      else
        "#{created} child traits created successfully."
      end

    {:noreply,
     socket
     |> put_flash(:info, message)
     |> assign(
       :selected_parent_trait,
       TraitManager.get_parent_trait_with_details(scope, parent_trait.id)
     )
     |> assign(:editor_mode, nil)
     |> assign(:batch_traits_text, "")}
  end

  def handle_event("edit_child_trait", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    child_trait = TraitManager.get_child_trait!(scope, id)
    changeset = Trait.changeset(child_trait, %{})

    {:noreply,
     socket
     |> assign(:editor_mode, :edit_child)
     |> assign(:editing_item, child_trait)
     |> assign(:form, to_form(changeset))}
  end

  def handle_event("save_child_trait", %{"trait" => trait_params}, socket) do
    scope = socket.assigns.current_scope
    child_trait = socket.assigns.editing_item
    parent_id = socket.assigns.selected_parent_trait.id

    case TraitManager.update_child_trait(scope, child_trait, trait_params) do
      {:ok, _trait} ->
        {:noreply,
         socket
         |> put_flash(:info, "Child trait updated successfully.")
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, parent_id)
         )
         |> assign(:editor_mode, nil)
         |> assign(:form, nil)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("delete_child_trait", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    child_trait = TraitManager.get_child_trait!(scope, id)
    parent_id = socket.assigns.selected_parent_trait.id

    case TraitManager.delete_child_trait(scope, child_trait) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Child trait deleted successfully.")
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, parent_id)
         )
         |> assign(:editor_mode, nil)}

      {:error, :has_associations} ->
        {:noreply,
         socket
         |> put_flash(:error, "Cannot delete trait with active associations (tags or groups).")}
    end
  end

  def handle_event("new_survey_question", _params, socket) do
    changeset = SurveyQuestion.changeset(%SurveyQuestion{}, %{})

    {:noreply,
     socket
     |> assign(:editor_mode, :new_survey_question)
     |> assign(:form, to_form(changeset))}
  end

  def handle_event("save_survey_question", %{"survey_question" => question_params}, socket) do
    scope = socket.assigns.current_scope
    parent_trait = socket.assigns.selected_parent_trait

    case TraitManager.create_survey_question(scope, parent_trait, question_params) do
      {:ok, _question} ->
        {:noreply,
         socket
         |> put_flash(:info, "Survey question created with answers for all children.")
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, parent_trait.id)
         )
         |> assign(:editor_mode, nil)
         |> assign(:form, nil)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("edit_survey_question", _params, socket) do
    question = socket.assigns.selected_parent_trait.survey_question
    changeset = SurveyQuestion.changeset(question, %{})

    {:noreply,
     socket
     |> assign(:editor_mode, :edit_survey_question)
     |> assign(:editing_item, question)
     |> assign(:form, to_form(changeset))}
  end

  def handle_event("update_survey_question", %{"survey_question" => question_params}, socket) do
    scope = socket.assigns.current_scope
    question = socket.assigns.editing_item
    parent_id = socket.assigns.selected_parent_trait.id

    case TraitManager.update_survey_question(scope, question, question_params) do
      {:ok, _question} ->
        {:noreply,
         socket
         |> put_flash(:info, "Survey question updated successfully.")
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, parent_id)
         )
         |> assign(:editor_mode, nil)
         |> assign(:form, nil)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("new_survey_answers", _params, socket) do
    scope = socket.assigns.current_scope
    parent_trait = socket.assigns.selected_parent_trait

    case TraitManager.create_survey_answers_for_missing_children(scope, parent_trait) do
      {:ok, count} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{count} survey answers created.")
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, parent_trait.id)
         )}

      {:error, :no_survey_question} ->
        {:noreply,
         socket
         |> put_flash(:error, "Please create a survey question first.")}
    end
  end

  def handle_event("edit_survey_answer", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    answer = TraitManager.get_survey_answer!(scope, id)
    changeset = SurveyAnswer.changeset(answer, %{})

    {:noreply,
     socket
     |> assign(:editor_mode, :edit_survey_answer)
     |> assign(:editing_item, answer)
     |> assign(:form, to_form(changeset))}
  end

  def handle_event("update_survey_answer", %{"survey_answer" => answer_params}, socket) do
    scope = socket.assigns.current_scope
    answer = socket.assigns.editing_item
    parent_id = socket.assigns.selected_parent_trait.id

    case TraitManager.update_survey_answer(scope, answer, answer_params) do
      {:ok, _answer} ->
        {:noreply,
         socket
         |> put_flash(:info, "Survey answer updated successfully.")
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, parent_id)
         )
         |> assign(:editor_mode, nil)
         |> assign(:form, nil)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  def handle_event("restripe_display_order", _params, socket) do
    scope = socket.assigns.current_scope
    parent_trait = socket.assigns.selected_parent_trait

    case TraitManager.restripe_child_display_order(scope, parent_trait) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Display order restriped successfully.")
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, parent_trait.id)
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to restripe display order.")}
    end
  end

  def handle_event("restripe_display_order_alphabetically", _params, socket) do
    scope = socket.assigns.current_scope
    parent_trait = socket.assigns.selected_parent_trait

    case TraitManager.restripe_child_display_order_alphabetically(scope, parent_trait) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Display order restriped alphabetically.")
         |> assign(
           :selected_parent_trait,
           TraitManager.get_parent_trait_with_details(scope, parent_trait.id)
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to restripe display order.")}
    end
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply,
     socket
     |> assign(:editor_mode, nil)
     |> assign(:editing_item, nil)
     |> assign(:form, nil)}
  end

  def render(assigns) do
    ~H"""
    <Layouts.admin {assigns}>
      <div class="flex h-screen">
        <AdminSidebar.sidebar current_user={@current_scope.user} current_path={@current_path} />

        <div class="flex min-w-0 grow flex-col">
          <AdminTopbar.topbar current_user={@current_scope.user} />

          <div class="overflow-auto">
            <.page class="max-w-[1600px]">
              <.page_header
                title="Trait manager"
                count={length(@parent_traits)}
                subtitle="Parent traits, their child traits, and the survey question and answers that tag them."
              >
                <:actions>
                  <button type="button" phx-click="new_parent_trait" class="btn btn-primary btn-sm">
                    <.icon name="hero-plus" class="size-4" /> New parent trait
                  </button>
                </:actions>
              </.page_header>

              <div class="grid items-start gap-6 xl:grid-cols-[220px_minmax(0,1fr)_300px] 2xl:grid-cols-[260px_minmax(0,1fr)_360px]">
                <.parent_trait_list
                  parent_traits={@parent_traits}
                  search_query={@search_query}
                  selected_parent_trait={@selected_parent_trait}
                />

                <div class="min-w-0">
                  <%= if @selected_parent_trait do %>
                    <.parent_trait_details
                      parent_trait={@selected_parent_trait}
                      trait_relationships={@trait_relationships}
                      exclusive_child_ids={@exclusive_child_ids}
                      relationship_matches={@relationship_matches}
                      relationship_query={@relationship_query}
                    />
                  <% else %>
                    <.panel>
                      <.empty_state icon="hero-square-3-stack-3d" title="Select a parent trait">
                        Pick one from the list to see its child traits and survey.
                      </.empty_state>
                    </.panel>
                  <% end %>
                </div>

                <div class="xl:sticky xl:top-6">
                  <%= case @editor_mode do %>
                    <% :new_parent -> %>
                      <.parent_trait_form
                        form={@form}
                        trait_categories={@trait_categories}
                        mode="new"
                        on_save="save_parent_trait"
                        on_cancel="cancel_edit"
                      />
                    <% :edit_parent -> %>
                      <.parent_trait_form
                        form={@form}
                        trait_categories={@trait_categories}
                        parent_trait={@editing_item}
                        mode="edit"
                        can_delete={@can_delete_parent}
                        on_save="save_parent_trait"
                        on_cancel="cancel_edit"
                        on_delete="delete_parent_trait"
                      />
                    <% :new_children -> %>
                      <.batch_children_form
                        parent_trait={@selected_parent_trait}
                        batch_traits_text={@batch_traits_text}
                        on_save="save_child_traits"
                        on_cancel="cancel_edit"
                      />
                    <% :edit_child -> %>
                      <.child_trait_form
                        form={@form}
                        child_trait={@editing_item}
                        show_skip={not @selected_parent_trait.skip_exempt}
                        on_save="save_child_trait"
                        on_cancel="cancel_edit"
                        on_delete={JS.push("delete_child_trait", value: %{id: @editing_item.id})}
                      />
                    <% :new_survey_question -> %>
                      <.survey_question_form
                        form={@form}
                        parent_trait={@selected_parent_trait}
                        mode="new"
                        on_save="save_survey_question"
                        on_cancel="cancel_edit"
                      />
                    <% :edit_survey_question -> %>
                      <.survey_question_form
                        form={@form}
                        parent_trait={@selected_parent_trait}
                        survey_question={@editing_item}
                        mode="edit"
                        on_save="update_survey_question"
                        on_cancel="cancel_edit"
                      />
                    <% :edit_survey_answer -> %>
                      <.survey_answer_form
                        form={@form}
                        survey_answer={@editing_item}
                        on_save="update_survey_answer"
                        on_cancel="cancel_edit"
                      />
                    <% nil -> %>
                      <.panel>
                        <.empty_state icon="hero-pencil-square" title="Select something to edit">
                          Use an edit or add button to open its form here.
                        </.empty_state>
                      </.panel>
                  <% end %>
                </div>
              </div>
            </.page>
          </div>
        </div>
      </div>
    </Layouts.admin>
    """
  end

  defp parent_trait_list(assigns) do
    ~H"""
    <.panel flush title="Parent traits">
      <div class="border-b border-base-300 px-4 py-3">
        <form phx-change="search">
          <label class="input input-sm w-full">
            <.icon name="hero-magnifying-glass" class="size-4 text-base-content/50" />
            <input
              type="text"
              placeholder="Search"
              class="grow"
              value={@search_query}
              phx-debounce="300"
              name="search"
              autocomplete="off"
            />
            <button
              :if={@search_query != ""}
              type="button"
              phx-click="clear_search"
              class="btn btn-ghost btn-xs btn-circle"
              aria-label="Clear search"
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </label>
        </form>
      </div>

      <p :if={@parent_traits == []} class="px-6 py-4 text-sm text-base-content/60">
        No parent traits found.
      </p>

      <ul :if={@parent_traits != []} class="max-h-[600px] space-y-0.5 overflow-y-auto p-2">
        <li :for={trait <- @parent_traits}>
          <button
            type="button"
            phx-click="select_parent"
            phx-value-id={trait.id}
            class={[
              "flex w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-sm transition-colors",
              if(@selected_parent_trait && @selected_parent_trait.id == trait.id,
                do: "bg-primary/10 font-medium text-primary",
                else: "hover:bg-base-200/60"
              )
            ]}
          >
            <span class="min-w-0 flex-1 truncate">{trait.trait_name}</span>
            <.icon name="hero-chevron-right" class="size-4 shrink-0 text-base-content/40" />
          </button>
        </li>
      </ul>
    </.panel>
    """
  end

  defp parent_trait_details(assigns) do
    ~H"""
    <.panel flush title={@parent_trait.trait_name} description={parent_trait_summary(@parent_trait)}>
      <:actions>
        <.icon_button
          icon="hero-pencil-square"
          label="Edit parent trait"
          phx-click="edit_parent_trait"
        />
      </:actions>

      <div class="flex items-start justify-between gap-4 border-b border-base-300 px-6 py-4">
        <div class="min-w-0">
          <p class="text-xs text-base-content/50">Survey question</p>
          <div class="mt-0.5 break-words text-sm">
            <%= if @parent_trait.survey_question do %>
              {raw(@parent_trait.survey_question.text)}
            <% else %>
              <span class="text-base-content/40">No survey question yet.</span>
            <% end %>
          </div>
        </div>
        <%= if @parent_trait.survey_question do %>
          <.icon_button
            icon="hero-pencil-square"
            label="Edit survey question"
            phx-click="edit_survey_question"
          />
        <% else %>
          <button type="button" phx-click="new_survey_question" class="btn btn-sm btn-ghost">
            <.icon name="hero-plus" class="size-4" /> Add question
          </button>
        <% end %>
      </div>

      <%= if @parent_trait.input_type == "single_select_zip" do %>
        <.empty_state
          icon="hero-map-pin"
          title={"Zip code data: #{@parent_trait.child_traits_count} entries"}
        >
          Zip code data is managed automatically and cannot be edited individually.
        </.empty_state>
        <div
          :if={not @parent_trait.skip_exempt}
          class="flex flex-wrap items-center justify-between gap-3 border-t border-base-300 px-6 py-4"
        >
          <%= if @parent_trait.skip_child do %>
            <span class="inline-flex items-center gap-2 text-sm">
              <.status_badge>Skip</.status_badge>
              {@parent_trait.skip_child.trait_name}
            </span>
            <.icon_button
              icon="hero-pencil-square"
              label="Edit skip answer"
              phx-click="edit_child_trait"
              phx-value-id={@parent_trait.skip_child.id}
            />
          <% else %>
            <p class="text-sm text-base-content/70">
              No skip answer yet. People can skip this zip once one exists.
            </p>
            <button type="button" phx-click="add_skip_answer" class="btn btn-sm btn-ghost">
              <.icon name="hero-plus" class="size-4" /> Add skip answer
            </button>
          <% end %>
        </div>
      <% else %>
        <div class="flex flex-wrap items-center justify-between gap-3 border-b border-base-300 px-6 py-3">
          <div class="flex items-center gap-2">
            <h3 class="text-sm font-semibold">Child traits</h3>
            <span class="rounded-full bg-base-200 px-2 py-0.5 text-xs text-base-content/70">
              {length(@parent_trait.child_traits)}
            </span>
          </div>
          <div class="flex flex-wrap items-center gap-1">
            <button type="button" phx-click="new_child_traits" class="btn btn-sm btn-ghost">
              <.icon name="hero-plus" class="size-4" /> Add child traits
            </button>
            <button type="button" phx-click="new_survey_answers" class="btn btn-sm btn-ghost">
              <.icon name="hero-plus" class="size-4" /> Add survey answers
            </button>
          </div>
        </div>

        <div class="overflow-x-auto">
          <table class="w-full text-left text-sm">
            <thead class="border-b border-base-300 bg-base-200/40 text-xs text-base-content/60">
              <tr>
                <th class="px-6 py-3 font-medium">Child trait</th>
                <th class="px-3 py-3 text-center font-medium">Order</th>
                <th class="px-3 py-3 text-center font-medium">Tags</th>
                <th class="px-3 py-3 text-center font-medium">Groups</th>
                <th class="w-0 px-3 py-3"><span class="sr-only">Edit child trait</span></th>
                <th class="border-l border-base-300 px-6 py-3 font-medium">Survey answer</th>
                <th class="w-0 px-3 py-3"><span class="sr-only">Edit survey answer</span></th>
              </tr>
            </thead>
            <tbody class="divide-y divide-base-300">
              <tr :if={@parent_trait.child_traits == []}>
                <td colspan="7" class="px-6 py-4 text-sm text-base-content/60">
                  No child traits yet.
                </td>
              </tr>
              <tr
                :for={child <- @parent_trait.child_traits}
                class="transition-colors hover:bg-base-200/40"
              >
                <td class="px-6 py-2.5 align-middle">
                  <span class="inline-flex items-center gap-2">
                    {child.trait_name}
                    <.status_badge :if={child.is_skipped_tag}>Skip</.status_badge>
                    <.status_badge :if={exclusive_child?(child, @parent_trait, @exclusive_child_ids)}>
                      Exclusive
                    </.status_badge>
                  </span>
                </td>
                <td class="px-3 py-2.5 text-center align-middle">{child.display_order}</td>
                <td class="px-3 py-2.5 text-center align-middle">{child.tags_count}</td>
                <td class="px-3 py-2.5 text-center align-middle">{child.grps_count}</td>
                <td class="px-3 py-2.5 align-middle">
                  <.icon_button
                    icon="hero-pencil-square"
                    label="Edit child trait"
                    phx-click="edit_child_trait"
                    phx-value-id={child.id}
                  />
                </td>
                <td class="border-l border-base-300 px-6 py-2.5 align-middle">
                  <%= if child.survey_answer do %>
                    {child.survey_answer.text}
                  <% else %>
                    <span class="text-base-content/40">-</span>
                  <% end %>
                </td>
                <td class="px-3 py-2.5 align-middle">
                  <.icon_button
                    :if={child.survey_answer}
                    icon="hero-pencil-square"
                    label="Edit survey answer"
                    phx-click="edit_survey_answer"
                    phx-value-id={child.survey_answer.id}
                  />
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      <% end %>

      <.trait_relationships
        parent_trait={@parent_trait}
        trait_relationships={@trait_relationships}
        relationship_matches={@relationship_matches}
        relationship_query={@relationship_query}
      />

      <:footer :if={@parent_trait.input_type != "single_select_zip"}>
        <span class="mr-auto text-xs text-base-content/50">Display order</span>
        <button type="button" phx-click="restripe_display_order" class="btn btn-sm btn-ghost">
          <.icon name="hero-arrows-up-down" class="size-4" /> Restripe as current
        </button>
        <button
          type="button"
          phx-click="restripe_display_order_alphabetically"
          class="btn btn-sm btn-ghost"
        >
          <.icon name="hero-bars-arrow-down" class="size-4" /> Restripe alphabetically
        </button>
      </:footer>
    </.panel>
    """
  end

  defp assign_relationships(socket, parent_id) do
    socket
    |> assign(:trait_relationships, TraitRelationships.list_for_parent(parent_id))
    |> assign(
      :exclusive_child_ids,
      MapSet.new(TraitRelationships.exclusive_child_ids(parent_id))
    )
  end

  defp exclusive_child?(%{is_skipped_tag: true}, _parent, _exclusive_ids), do: false

  defp exclusive_child?(_child, %{input_type: "single_select"}, _exclusive_ids), do: true

  defp exclusive_child?(child, _parent, exclusive_ids) do
    child.is_exclusive || MapSet.member?(exclusive_ids, child.id)
  end

  defp relationship_label(%{kind: "conflicts", severity: "soft"}), do: "conflicts · soft"
  defp relationship_label(%{kind: "conflicts"}), do: "conflicts · hard"
  defp relationship_label(%{kind: "excludes", severity: "soft"}), do: "excludes · may not want"
  defp relationship_label(%{kind: "excludes"}), do: "excludes · will not want"
  defp relationship_label(%{kind: "prerequisite"}), do: "Prerequisite"
  defp relationship_label(%{kind: kind}), do: kind

  # Directed kinds read left to right; conflicts is the same either way.
  defp relationship_joiner(%{kind: "conflicts"}), do: "and"
  defp relationship_joiner(%{kind: "requires"}), do: "→ usually has"
  defp relationship_joiner(%{kind: "excludes"}), do: "→ keep out"
  defp relationship_joiner(%{kind: "prerequisite"}), do: "→ applies when saved:"

  defp last_prerequisite?(%{kind: "prerequisite", trait_id: id}, relationships) do
    Enum.count(relationships, &(&1.kind == "prerequisite" and &1.trait_id == id)) == 1
  end

  defp last_prerequisite?(_, _), do: false

  defp relationship_error(changeset) do
    changeset.errors
    |> Enum.map(fn {field, {message, _}} -> "#{field} #{message}" end)
    |> Enum.join(", ")
    |> case do
      "" -> "Could not add that relationship."
      text -> text
    end
  end

  defp trait_relationships(assigns) do
    ~H"""
    <div class="border-t border-base-300 px-6 py-4">
      <h3 class="text-sm font-semibold">Relationships</h3>
      <p class="mt-1 text-xs text-base-content/60">
        Hard conflicts light both tags red. Soft conflicts light them yellow. Requires lights only the first trait, when the second is missing.
        Excludes is marketer advice, read left to right: a target that includes the first trait will (hard) or may (soft) want to keep out people with the second. It never flags a person's data.
        A question with prerequisites applies when any of its linked answers is saved.
      </p>
      <ul :if={@trait_relationships != []} class="mt-3 space-y-2">
        <li
          :for={relationship <- @trait_relationships}
          class="flex items-start justify-between gap-3 text-sm"
        >
          <span class="min-w-0">
            <span class="font-medium">{relationship_label(relationship)}</span>
            {relationship.trait.trait_name} {relationship_joiner(relationship)} {relationship.related_trait.trait_name}
            <span :if={relationship.note} class="block text-xs text-base-content/60">
              {relationship.note}
            </span>
          </span>
          <button
            :if={relationship.kind != "prerequisite" or relationship.trait_id == @parent_trait.id}
            type="button"
            phx-click="remove_trait_relationship"
            phx-value-id={relationship.id}
            phx-value-unconditional={
              to_string(last_prerequisite?(relationship, @trait_relationships))
            }
            data-confirm={
              if last_prerequisite?(relationship, @trait_relationships),
                do: "Remove the last prerequisite and make this question apply to everyone?"
            }
            class="btn btn-ghost btn-xs shrink-0"
          >
            Remove
          </button>
        </li>
      </ul>
      <form
        phx-change="search_relationship_traits"
        phx-submit="add_trait_relationship"
        class="mt-3 grid gap-2"
      >
        <div class="grid grid-cols-2 gap-2">
          <select name="kind" class="select select-sm w-full">
            <option value="conflicts">Conflicts (both ways)</option>
            <option value="requires">Requires (first → second)</option>
            <option value="excludes">Excludes (targeting first keeps out second)</option>
            <option value="prerequisite">Prerequisite (question → answer)</option>
          </select>
          <select name="severity" class="select select-sm w-full">
            <option value="hard">Hard (will not want)</option>
            <option value="soft">Soft (may not want)</option>
          </select>
          <select name="trait_id" class="select select-sm w-full">
            <option value={@parent_trait.id}>{@parent_trait.trait_name}</option>
            <option :for={child <- relationship_sides(@parent_trait)} value={child.id}>
              {child.trait_name}
            </option>
          </select>
        </div>
        <input
          type="text"
          name="q"
          value={@relationship_query}
          phx-debounce="300"
          placeholder="Search the other trait"
          class="input input-sm w-full"
          autocomplete="off"
        />
        <select name="related_trait_id" class="select select-sm w-full">
          <option value="">Choose a match</option>
          <option :for={match <- @relationship_matches} value={match.id}>
            {match.trait_name}
          </option>
        </select>
        <input
          type="text"
          name="note"
          placeholder="Note for the person, if the names are not enough"
          class="input input-sm w-full"
        />
        <button type="submit" class="btn btn-sm btn-ghost justify-self-start">
          Add relationship
        </button>
      </form>
    </div>
    """
  end

  defp relationship_sides(%{input_type: "single_select_zip"}), do: []

  defp relationship_sides(%{child_traits: children})
       when is_list(children) and length(children) > 80,
       do: []

  defp relationship_sides(%{child_traits: children}) when is_list(children), do: children
  defp relationship_sides(_), do: []

  defp sensitivity_label(0), do: "0 — Everyday"
  defp sensitivity_label(1), do: "1 — Personal"
  defp sensitivity_label(2), do: "2 — Very personal"

  defp parent_trait_summary(parent_trait) do
    category =
      if parent_trait.trait_category, do: parent_trait.trait_category.name, else: "None"

    [
      "Category: #{category}",
      "Sensitivity: #{sensitivity_label(parent_trait.sensitivity_score)}",
      parent_trait.has_search_filter && "Search filter on",
      parent_trait.search_terms != [] && "Also: #{Enum.join(parent_trait.search_terms, ", ")}"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp parent_trait_form(assigns) do
    ~H"""
    <.form for={@form} phx-submit={@on_save}>
      <.panel
        title={if @mode == "new", do: "New parent trait", else: "Edit parent trait"}
        description={if @mode == "edit", do: @parent_trait.trait_name}
      >
        <.input field={@form[:trait_name]} type="text" label="Trait name" required />

        <fieldset class="fieldset mb-2">
          <label>
            <span class="fieldset-label mb-1">Input type</span>
            <select name="trait[input_type]" class="select w-full" required>
              <option value="">Select input type...</option>
              <option
                value="single_select"
                selected={Phoenix.HTML.Form.input_value(@form, :input_type) == "single_select"}
              >
                Single Select
              </option>
              <option
                value="multi_select"
                selected={Phoenix.HTML.Form.input_value(@form, :input_type) == "multi_select"}
              >
                Multi Select
              </option>
              <option
                value="single_select_zip"
                selected={Phoenix.HTML.Form.input_value(@form, :input_type) == "single_select_zip"}
              >
                Zip Select
              </option>
            </select>
          </label>
        </fieldset>

        <fieldset class="fieldset mb-2">
          <label>
            <span class="fieldset-label mb-1">Trait category</span>
            <select name="trait[trait_category_id]" class="select w-full" required>
              <option value="">Select category...</option>
              <option
                :for={category <- @trait_categories}
                value={category.id}
                selected={Phoenix.HTML.Form.input_value(@form, :trait_category_id) == category.id}
              >
                {category.name}
              </option>
            </select>
          </label>
        </fieldset>

        <.input
          :if={@mode == "edit"}
          field={@form[:display_order]}
          type="number"
          label="Display order"
          required
        />

        <div>
          <.input
            field={@form[:has_search_filter]}
            type="checkbox"
            label="Show a search box when tagging"
          />
          <p class="text-xs text-base-content/60">
            Matches the title, answer text, and meta fields. Zip parents keep the zip picker.
          </p>
        </div>

        <.search_terms_input form={@form} />

        <.input
          field={@form[:sensitivity_score]}
          type="select"
          label="Sensitivity"
          options={for score <- 0..2, do: {sensitivity_label(score), score}}
          aria-describedby="trait-sensitivity-hint"
          required
        />
        <p id="trait-sensitivity-hint" class="text-xs text-base-content/70">
          How private a tag may feel to someone. This does not change how the tag is protected.
        </p>

        <.input field={@form[:skip_exempt]} type="checkbox" label="Skip exempt" />
        <p class="text-xs text-base-content/60">
          Checked parents never get an automatic skip answer. Home Zip stays checked.
        </p>
        <.input
          field={@form[:nudge_text]}
          type="textarea"
          label="Nudge"
          placeholder="Your tastes may have changed since you skipped this one."
        />
        <p class="text-xs text-base-content/60">
          Shown once in the Builder after a skip passes the ripen days. Leave blank to stay quiet.
        </p>

        <.input
          field={@form[:builder_headline]}
          type="text"
          label="Builder card question"
          placeholder="How do you usually get around?"
          maxlength="90"
        />
        <p class="text-xs text-base-content/60">
          Short and conversational. Leave blank to show the survey question.
        </p>
        <.input
          field={@form[:builder_description]}
          type="text"
          label="Builder card supporting line"
          maxlength="160"
        />
        <p class="text-xs text-base-content/60">
          Kept on file. Cards show only the question.
        </p>
        <.input
          field={@form[:builder_enabled]}
          type="checkbox"
          label="Suggest in Builder"
        />
        <.input
          field={@form[:prerequisite_for_targeting]}
          type="checkbox"
          label="Also require for targeting"
        />
        <p class="text-xs text-base-content/60">
          Campaigns using this trait must include a qualifying answer in a separate Include group.
        </p>

        <div class="mt-4 grid grid-cols-2 gap-x-3">
          <p class="col-span-2 mb-1 text-xs font-medium text-base-content/70">
            Honest answer count
          </p>
          <.input field={@form[:ideal_min_tags]} type="number" label="Ideal minimum" min="0" />
          <.input field={@form[:ideal_max_tags]} type="number" label="Ideal maximum" min="0" />
          <.input field={@form[:hard_max_tags]} type="number" label="Hard maximum" min="0" />
          <p class="col-span-2 mb-1 mt-2 text-xs font-medium text-base-content/70">
            Freshness, in days
          </p>
          <.input field={@form[:unripe_days]} type="number" label="Unripe" min="0" />
          <.input field={@form[:ripen_days]} type="number" label="Ripen" min="0" />
          <.input field={@form[:stale_days]} type="number" label="Stale" min="0" />
          <.input field={@form[:expired_days]} type="number" label="Expired" min="0" />
        </div>

        <p
          :if={@mode == "edit" && assigns[:on_delete] && assigns[:can_delete] == false}
          class="text-xs text-base-content/60"
        >
          Cannot delete: trait or children have active tags or groups
        </p>

        <:footer>
          <button
            :if={@mode == "edit" && assigns[:on_delete]}
            type="button"
            phx-click={assigns[:can_delete] != false && @on_delete}
            data-confirm={
              assigns[:can_delete] != false &&
                "Delete this parent trait and all children? This cannot be undone."
            }
            disabled={assigns[:can_delete] == false}
            class="btn btn-sm btn-ghost mr-auto text-error"
            title={
              assigns[:can_delete] == false &&
                "Cannot delete: trait or children have active tags or groups"
            }
          >
            <.icon name="hero-trash" class="size-4" /> Delete
          </button>
          <button type="button" phx-click={@on_cancel} class="btn btn-ghost">Cancel</button>
          <.button variant="primary" phx-disable-with="Saving...">Save</.button>
        </:footer>
      </.panel>
    </.form>
    """
  end

  defp batch_children_form(assigns) do
    ~H"""
    <.form for={%{}} phx-submit={@on_save}>
      <.panel title="Add child traits" description={"Parent trait: #{@parent_trait.trait_name}"}>
        <fieldset class="fieldset mb-2">
          <label>
            <span class="fieldset-label mb-1">New traits, one per line</span>
            <textarea
              name="traits_text"
              class="textarea h-64 w-full text-sm"
              placeholder="Enter trait names, one per line"
            >{@batch_traits_text}</textarea>
          </label>
        </fieldset>
        <:footer>
          <button type="button" phx-click={@on_cancel} class="btn btn-ghost">Cancel</button>
          <.button variant="primary" phx-disable-with="Adding...">Add trait(s)</.button>
        </:footer>
      </.panel>
    </.form>
    """
  end

  attr :form, :any, required: true

  defp search_terms_input(assigns) do
    ~H"""
    <div>
      <.input
        field={@form[:search_terms]}
        type="text"
        label="Search terms"
        value={search_terms_value(@form)}
        placeholder="ceramics, clay, wheel throwing"
      />
      <p class="text-xs text-base-content/60">
        Comma-separated words people might use for this ({Trait.max_search_terms()} at most). Builder search and assistants' trait search match them.
      </p>
    </div>
    """
  end

  defp search_terms_value(form) do
    case Phoenix.HTML.Form.input_value(form, :search_terms) do
      terms when is_list(terms) -> Enum.join(terms, ", ")
      terms when is_binary(terms) -> terms
      _ -> ""
    end
  end

  defp child_trait_form(assigns) do
    ~H"""
    <.form for={@form} phx-submit={@on_save}>
      <.panel title="Edit child trait" description={@child_trait.trait_name}>
        <p :if={@child_trait.is_skipped_tag} class="flex items-center gap-2 text-sm">
          <.status_badge>Skip</.status_badge>
          <span class="text-base-content/60">This child is the skip answer.</span>
        </p>

        <div class="grid gap-x-4 sm:grid-cols-2 xl:grid-cols-1">
          <.input field={@form[:trait_name]} type="text" label="Trait name" required />
          <.input field={@form[:display_order]} type="number" label="Display order" required />
        </div>

        <.search_terms_input form={@form} />

        <.input field={@form[:is_exclusive]} type="checkbox" label="Exclusive answer" />
        <p class="text-xs text-base-content/60">
          A mix of this answer with others shows a warning. Tags already saved are left for the person to change. A skip answer is always flagged.
        </p>

        <div :if={@show_skip}>
          <.input field={@form[:is_skipped_tag]} type="checkbox" label="Skip answer" />
          <p class="text-xs text-base-content/60">
            <%= if @child_trait.is_skipped_tag do %>
              This parent must keep one skip answer. Check this on another child to move it.
            <% else %>
              Checking this moves the skip answer onto this child.
            <% end %>
          </p>
        </div>

        <:footer>
          <button
            type="button"
            phx-click={@on_delete}
            data-confirm="Delete this child trait? This cannot be undone."
            class="btn btn-sm btn-ghost mr-auto text-error"
          >
            <.icon name="hero-trash" class="size-4" /> Delete
          </button>
          <button type="button" phx-click={@on_cancel} class="btn btn-ghost">Cancel</button>
          <.button variant="primary" phx-disable-with="Saving...">Save</.button>
        </:footer>
      </.panel>
    </.form>
    """
  end

  defp survey_question_form(assigns) do
    ~H"""
    <.form for={@form} phx-submit={@on_save}>
      <.panel
        title={if @mode == "new", do: "New survey question", else: "Edit survey question"}
        description={"Parent trait: #{@parent_trait.trait_name}"}
      >
        <fieldset class="fieldset mb-2">
          <label>
            <span class="fieldset-label mb-1">Survey question</span>
            <textarea name="survey_question[text]" class="textarea h-32 w-full" required>{Phoenix.HTML.Form.input_value(@form, :text)}</textarea>
          </label>
        </fieldset>
        <:footer>
          <button type="button" phx-click={@on_cancel} class="btn btn-ghost">Cancel</button>
          <.button variant="primary" phx-disable-with="Saving...">
            {if @mode == "new", do: "Create survey question", else: "Update survey question"}
          </.button>
        </:footer>
      </.panel>
    </.form>
    """
  end

  defp survey_answer_form(assigns) do
    ~H"""
    <.form for={@form} phx-submit={@on_save}>
      <.panel title="Edit survey answer">
        <dl class="grid gap-x-6 gap-y-4">
          <.detail_item
            label="Parent trait"
            value={
              if @survey_answer.survey_question,
                do: @survey_answer.survey_question.trait.trait_name,
                else: "N/A"
            }
          />
          <.detail_item
            label="Current survey question"
            value={
              if @survey_answer.survey_question,
                do: @survey_answer.survey_question.text,
                else: "N/A"
            }
          />
          <.detail_item
            label="Selected trait"
            value={
              Enum.find(
                @survey_answer.survey_question.trait.child_traits,
                &(&1.id == @survey_answer.trait_id)
              ).trait_name
            }
          />
          <.detail_item label="Current survey answer" value={@survey_answer.text} />
        </dl>

        <fieldset class="fieldset mb-2">
          <label>
            <span class="fieldset-label mb-1">Survey answer</span>
            <textarea name="survey_answer[text]" class="textarea h-32 w-full" required>{Phoenix.HTML.Form.input_value(@form, :text)}</textarea>
          </label>
        </fieldset>
        <:footer>
          <button type="button" phx-click={@on_cancel} class="btn btn-ghost">Cancel</button>
          <.button variant="primary" phx-disable-with="Saving...">Update survey answer</.button>
        </:footer>
      </.panel>
    </.form>
    """
  end
end
