defmodule QlariusWeb.MeFileLive do
  use QlariusWeb, :live_view

  alias Qlarius.YouData.Traits
  alias Qlarius.YouData.TraitSearch
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.QualityConfirmations
  alias Qlarius.YouData.TagQuality
  alias QlariusWeb.Live.Helpers.ZipCodeLookup

  import QlariusWeb.MeFileHTML
  import QlariusWeb.PWAHelpers

  on_mount {QlariusWeb.DetectMobile, :detect_mobile}

  @impl true
  def render(assigns) do
    ~H"""
    <div id="mefile-pwa-detect" phx-hook="HiPagePWADetect MeFilePanelScroll">
      <Layouts.mobile {assigns}>
        <:modals>
          <.tag_edit_modal
            trait_in_edit={@trait_in_edit}
            me_file_id={@current_scope.user.me_file.id}
            selected_ids={@selected_child_trait_ids || []}
            show_modal={@show_modal}
            show_delete_confirm={@show_delete_confirm}
            show_skip_conflict={@show_skip_conflict}
            show_empty_selection={@show_empty_selection}
            show_modal_skip={@show_modal_skip}
            zip_lookup_input={@zip_lookup_input}
            zip_lookup_trait={@zip_lookup_trait}
            zip_lookup_valid={@zip_lookup_valid}
            current_values={@trait_in_edit_values}
            zip_lookup_error={@zip_lookup_error}
            dual_pane={true}
            show_expanded_tags={@show_expanded_tags}
            quality={quality_entry(@tag_quality, @trait_in_edit)}
            timezone={@timezone}
            mode={@tag_modal_mode}
          />
        </:modals>

        <div class="mefile-intro mb-6">
          <div class="mefile-intro-row">
            <Layouts.mobile_page_intro class="text-xl !mb-0 min-w-0">
              These are your tags. Tap to edit. Add to build more.
            </Layouts.mobile_page_intro>

            <div :if={@tag_status_options != []} class="mefile-status-pills flex shrink-0 items-center">
              <.pill_join_selector label="Tag status">
                <.pill_join_item
                  :for={status <- @tag_status_options}
                  active={@tag_status == status}
                  class={status != "all" && "mefile-status__color"}
                  phx-click="set_tag_status"
                  phx-value-status={status}
                  aria-label={status_pill_label(status)}
                  aria-pressed={to_string(@tag_status == status)}
                >
                  <span :if={status == "all"}>All</span>
                  <.icon
                    :if={status == "confirmed"}
                    name="hero-check"
                    class="!size-3.5 text-success"
                  />
                  <span
                    :if={status not in ["all", "confirmed"]}
                    class={"mefile-status__dot trait-signal--#{status}"}
                    aria-hidden="true"
                  >
                  </span>
                </.pill_join_item>
              </.pill_join_selector>
            </div>
          </div>
          <p :if={@tag_status != "all" and not @tags_loading} class="mefile-status__explain">
            {status_explanation(@tag_status, displayed_tag_count(@tag_display_map))}
          </p>
        </div>

        <.tags_display
          tag_display_map={@tag_display_map}
          tag_display_mode={@tag_display_mode}
          tag_search={@tag_search}
          tag_search_epoch={@tag_search_epoch}
          tag_status={@tag_status}
          match_notes={@tag_match_notes}
          quality={@tag_quality}
          loading={@tags_loading}
        />

        <:floating_actions>
          <.mefile_floating_toolbar
            tag_search={@tag_search}
            tag_display_mode={@tag_display_mode}
            show_tag_search={@show_tag_search}
          />
        </:floating_actions>
      </Layouts.mobile>
    </div>
    """
  end

  def handle_event("edit_tags", %{"id" => trait_id}, socket) do
    {trait_id, _} = Integer.parse(trait_id)
    {:ok, trait} = Traits.get_trait_with_full_survey_data!(trait_id)

    selected_ids =
      selected_child_trait_ids_from_map(
        socket.assigns.me_file_tag_map_by_category_trait_tag,
        trait.id
      )

    socket =
      socket
      |> assign(:trait_in_edit, trait)
      |> assign(
        :trait_in_edit_values,
        parent_trait_values(
          Enum.flat_map(socket.assigns.me_file_tag_map_by_category_trait_tag, &elem(&1, 1)),
          trait.id
        )
      )
      |> assign(:selected_child_trait_ids, selected_ids)
      |> assign(:show_modal_skip, selected_ids == [])
      |> assign(:tag_modal_mode, tag_modal_mode(quality_entry(socket.assigns.tag_quality, trait)))
      |> assign(:show_modal, true)
      |> assign(:show_delete_confirm, false)
      |> assign(:show_skip_conflict, false)
      |> assign(:show_empty_selection, false)
      |> ZipCodeLookup.initialize_zip_lookup_assigns()
      |> push_event("scroll-tag-list-to-top", %{})

    {:noreply, socket}
  end

  @impl true
  def handle_event("close_modal", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_modal, false)
     |> assign(:show_delete_confirm, false)
     |> assign(:show_skip_conflict, false)
     |> assign(:show_empty_selection, false)}
  end

  def handle_event("request_delete_confirm", _params, socket) do
    if (socket.assigns.selected_child_trait_ids || []) == [] do
      {:noreply, socket}
    else
      {:noreply, assign(socket, :show_delete_confirm, !socket.assigns.show_delete_confirm)}
    end
  end

  def handle_event("cancel_delete_confirm", _params, socket) do
    {:noreply, assign(socket, :show_delete_confirm, false)}
  end

  @impl true
  def handle_event("delete_trait", %{"id" => trait_id}, socket) do
    {trait_id, _} = Integer.parse(trait_id)
    IO.inspect(trait_id)
    # Traits.delete_trait_tags(trait_id, socket.assigns.current_scope.user.id)

    # socket =
    #   socket
    #   |> assign_stats()
    #   |> assign_categories()

    {:noreply, socket}
  end

  def handle_event("begin_tag_edit", _params, socket) do
    {:noreply, assign(socket, :tag_modal_mode, "edit")}
  end

  def handle_event("confirm_tag_accuracy", _params, socket) do
    quality = quality_entry(socket.assigns.tag_quality, socket.assigns.trait_in_edit)
    %{conflicts: conflicts, count: count?} = open_confirmations(quality)
    me_file_id = socket.assigns.current_scope.user.me_file.id
    parent_id = socket.assigns.trait_in_edit.id

    results =
      []
      |> then(fn acc ->
        if conflicts == [] do
          acc
        else
          [
            QualityConfirmations.confirm_ids(me_file_id, "conflict", Enum.join(conflicts, ","))
            | acc
          ]
        end
      end)
      |> then(fn acc ->
        if count?,
          do: [QualityConfirmations.confirm(me_file_id, "count", parent_id) | acc],
          else: acc
      end)

    if :ok in results do
      {:noreply,
       socket
       |> assign(:show_modal, false)
       |> assign(:show_delete_confirm, false)
       |> assign(:show_skip_conflict, false)
       |> assign_tag_quality()
       |> assign_filtered_tag_display()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("confirm_quality", %{"kind" => kind, "id" => id}, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id

    case QualityConfirmations.confirm_ids(me_file_id, kind, id) do
      :ok -> {:noreply, assign_tag_quality(socket)}
      :error -> {:noreply, socket}
    end
  end

  def handle_event("withdraw_quality", %{"kind" => kind, "id" => id}, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id

    case QualityConfirmations.withdraw_ids(me_file_id, kind, to_string(id)) do
      :ok -> {:noreply, assign_tag_quality(socket)}
      :error -> {:noreply, socket}
    end
  end

  def handle_event("save_tags", %{"trait_id" => trait_id} = params, socket) do
    {trait_id, _} = Integer.parse(trait_id)
    child_trait_ids = child_trait_ids_from_form_params(params)

    cond do
      child_trait_ids == [] ->
        {:noreply, assign(socket, :show_empty_selection, true)}

      Traits.mixed_skip_selection?(socket.assigns.trait_in_edit, child_trait_ids) ->
        {:noreply, reveal_skip_conflict(socket)}

      true ->
        persist_me_file_tags(socket, trait_id, child_trait_ids)
    end
  end

  def handle_event("skip_trait", _params, socket) do
    case modal_skip_child(socket.assigns.trait_in_edit) do
      %{id: child_id} ->
        persist_me_file_tags(socket, socket.assigns.trait_in_edit.id, [child_id])

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("skip_parent_trait", %{"id" => parent_id}, socket) do
    {parent_id, _} = Integer.parse(parent_id)
    {:noreply, skip_unanswered_parent(socket, parent_id)}
  end

  def handle_event("lookup_zip_code", %{"zip_code_input" => zip_code}, socket) do
    socket = ZipCodeLookup.handle_zip_lookup(socket, zip_code)
    {:noreply, socket}
  end

  def handle_event("confirm_delete_tags", _params, socket) do
    trait_id = socket.assigns.trait_in_edit.id
    child_trait_ids = socket.assigns.selected_child_trait_ids || []

    if child_trait_ids == [] do
      {:noreply, socket}
    else
      socket =
        socket
        |> push_event("animate_trait", %{trait_id: trait_id, delay_ms: 0, value: "delete_fade"})
        |> assign(:show_modal, false)
        |> assign(:show_delete_confirm, false)

      Process.send_after(
        self(),
        {:perform_tag_deletion, trait_id, child_trait_ids, socket.assigns.current_scope},
        950
      )

      {:noreply, socket}
    end
  end

  def handle_event("pwa_detected", params, socket) do
    handle_pwa_detection(socket, params)
  end

  def handle_event("referral_code_from_storage", _params, socket) do
    {:noreply, socket}
  end

  def handle_event("set_tag_view", %{"expanded" => expanded}, socket) do
    {:noreply, assign(socket, :show_expanded_tags, expanded == "true")}
  end

  def handle_event("toggle_tag_search", _params, socket) do
    show = !socket.assigns.show_tag_search

    {:noreply,
     socket
     |> assign(:show_tag_search, show)}
  end

  def handle_event("hide_tag_search", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_tag_search, false)}
  end

  def handle_event("tag_search_changed", params, socket) do
    search = Map.get(params, "tag_search", "")

    {:noreply,
     socket
     |> assign(:tag_search, search)
     |> assign_filtered_tag_display()
     |> bump_tag_search_epoch()
     |> push_event("scroll-mefile-tags-to-top", %{})}
  end

  def handle_event("clear_tag_search", _params, socket) do
    {:noreply,
     socket
     |> assign(:tag_search, "")
     |> assign_me_file_tags()
     |> assign_filtered_tag_display()
     |> bump_tag_search_epoch()
     |> push_event("scroll-mefile-tags-to-top", %{})}
  end

  def handle_event("set_tag_status", %{"status" => status}, socket)
      when status in ~w(all green confirmed yellow red neutral) do
    {:noreply,
     socket
     |> assign(:tag_status, status)
     |> assign_filtered_tag_display()
     |> push_event("scroll-mefile-tags-to-top", %{})}
  end

  def handle_event("set_tag_display_mode", %{"mode" => mode}, socket)
      when mode in ~w(tag list) do
    me_file = socket.assigns.current_scope.user.me_file

    case MeFiles.update_tag_display_mode(me_file, mode) do
      {:ok, updated_me_file} ->
        {:noreply,
         socket
         |> assign(:tag_display_mode, updated_me_file.tag_display_mode)}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not update display mode")}
    end
  end

  def handle_event("sync_tag_selection", params, socket) do
    case socket.assigns.trait_in_edit do
      %{input_type: type} when type in ["multi_select", "single_select"] ->
        ids = child_trait_ids_from_form_params(params)

        {:noreply,
         socket
         |> assign(:selected_child_trait_ids, ids)
         |> assign(:show_skip_conflict, false)
         |> assign(:show_empty_selection, false)}

      _ ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_info({:clear_skip_conflict, token}, socket) do
    if socket.assigns[:skip_conflict_token] == token do
      {:noreply, assign(socket, :show_skip_conflict, false)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:perform_tag_deletion, trait_id, child_trait_ids, current_scope}, socket) do
    # Remove the selected tags from the me_file
    :ok =
      MeFiles.delete_mefile_tags(
        current_scope.user.me_file.id,
        trait_id,
        child_trait_ids
      )

    me_file_id = current_scope.user.me_file.id
    updated_parent_tuple = MeFiles.parent_trait_with_tags_for_mefile(me_file_id, trait_id)

    socket =
      socket
      |> update(:me_file_tag_map_by_category_trait_tag, fn cat_map ->
        cat_map
        |> Enum.map(fn {category, parent_traits} ->
          {category,
           Enum.map(parent_traits, fn
             {id, _name, _order, _tags} when id == trait_id -> updated_parent_tuple
             other -> other
           end)}
        end)
        |> Enum.reject(fn {_category, parent_traits} -> parent_traits == [] end)
      end)
      |> assign(:selected_child_trait_ids, [])
      |> assign_tag_quality()
      |> assign_filtered_tag_display()

    {:noreply, socket}
  end

  @impl true
  def mount(params, session, socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id

    socket =
      socket
      |> assign(:title, "MeFile")
      |> assign(:current_path, "/me_file")
      |> assign(:me_file_tag_map_by_category_trait_tag, [])
      |> assign(:tag_display_map, [])
      |> assign(:tag_match_notes, %{})
      |> assign(:tag_quality, %{})
      |> assign(:tags_loading, true)
      |> assign(:trait_in_edit, nil)
      |> assign(:trait_in_edit_values, [])
      |> assign(:selected_child_trait_ids, [])
      |> assign(:show_modal, false)
      |> assign(:show_delete_confirm, false)
      |> assign(:show_skip_conflict, false)
      |> assign(:show_empty_selection, false)
      |> assign(:show_modal_skip, false)
      |> assign(:tag_modal_mode, "edit")
      |> assign(:zip_lookup_input, "")
      |> assign(:zip_lookup_trait, nil)
      |> assign(:zip_lookup_valid, false)
      |> assign(:zip_lookup_error, nil)
      |> assign(:show_expanded_tags, false)
      |> assign(:tag_search, "")
      |> assign(:tag_search_epoch, 0)
      |> assign(:tag_status, requested_tag_status(params))
      |> assign(:tag_status_options, [])
      |> assign(:show_tag_search, false)
      |> assign_tag_display_mode()
      |> init_pwa_assigns(session)

    socket =
      if connected?(socket) do
        start_async(socket, :me_file_tags, fn ->
          MeFiles.me_file_tag_map_by_category_trait_tag(me_file_id)
        end)
      else
        socket
      end

    ok(socket)
  end

  @impl true
  def handle_async(:me_file_tags, {:ok, tag_map}, socket) do
    {:noreply,
     socket
     |> assign(:me_file_tag_map_by_category_trait_tag, tag_map)
     |> assign(:tags_loading, false)
     |> assign_tag_quality()
     |> assign_filtered_tag_display()}
  end

  def handle_async(:me_file_tags, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:tags_loading, false)
     |> put_flash(:error, "Could not load tags")}
  end

  defp assign_tag_display_mode(socket) do
    mode =
      case socket.assigns.current_scope.user.me_file do
        %{tag_display_mode: mode} when mode in ~w(tag list) -> mode
        _ -> "list"
      end

    assign(socket, :tag_display_mode, mode)
  end

  defp assign_me_file_tags(socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id

    assign(
      socket,
      :me_file_tag_map_by_category_trait_tag,
      MeFiles.me_file_tag_map_by_category_trait_tag(me_file_id)
    )
  end

  defp reveal_skip_conflict(socket) do
    token = System.unique_integer([:positive])
    Process.send_after(self(), {:clear_skip_conflict, token}, 3_000)

    socket
    |> assign(:show_skip_conflict, true)
    |> assign(:show_delete_confirm, false)
    |> assign(:skip_conflict_token, token)
  end

  defp persist_me_file_tags(socket, trait_id, child_trait_ids) do
    id_to_name_map =
      case socket.assigns.trait_in_edit.child_traits do
        %Ecto.Association.NotLoaded{} ->
          %{}

        child_traits when is_list(child_traits) ->
          Enum.reduce(child_traits, %{}, fn ct, acc ->
            label =
              if ct.is_skipped_tag do
                ct.trait_name
              else
                (ct.survey_answer && ct.survey_answer.text) || ct.trait_name
              end

            Map.put(acc, ct.id, label)
          end)

        _ ->
          %{}
      end

    :ok =
      MeFiles.create_replace_mefile_tags(
        socket.assigns.current_scope.user.me_file.id,
        trait_id,
        child_trait_ids,
        socket.assigns.current_scope.user.id,
        id_to_name_map
      )

    me_file_id = socket.assigns.current_scope.user.me_file.id
    updated_parent_tuple = MeFiles.parent_trait_with_tags_for_mefile(me_file_id, trait_id)

    socket =
      socket
      |> update(:me_file_tag_map_by_category_trait_tag, fn cat_map ->
        Enum.map(cat_map, fn {category, parent_traits} ->
          {category,
           Enum.map(parent_traits, fn
             {id, _name, _order, _tags} when id == trait_id -> updated_parent_tuple
             other -> other
           end)}
        end)
      end)
      |> assign(:selected_child_trait_ids, Enum.map(elem(updated_parent_tuple, 3), &elem(&1, 0)))
      |> assign(:show_modal, false)
      |> assign(:show_delete_confirm, false)
      |> assign(:show_skip_conflict, false)
      |> assign_tag_quality()
      |> assign_filtered_tag_display()
      |> push_event("animate_trait", %{trait_id: trait_id, delay_ms: 250, value: "update_pulse"})

    {:noreply, socket}
  end

  defp skip_unanswered_parent(socket, parent_id) do
    parent = Traits.get_trait!(parent_id)
    me_file_id = socket.assigns.current_scope.user.me_file.id
    existing = MeFiles.existing_tags_per_parent_trait(me_file_id, parent_id)
    skip = Traits.active_skipped_child(parent_id)

    cond do
      QlariusWeb.Components.TraitComponents.protected_trait_name?(parent.trait_name) ->
        socket

      parent.skip_exempt ->
        socket

      existing != [] ->
        socket

      is_nil(skip) ->
        socket

      true ->
        :ok =
          MeFiles.create_replace_mefile_tags(
            me_file_id,
            parent_id,
            [skip.id],
            socket.assigns.current_scope.user.id
          )

        updated_parent_tuple = MeFiles.parent_trait_with_tags_for_mefile(me_file_id, parent_id)

        socket
        |> update(:me_file_tag_map_by_category_trait_tag, fn cat_map ->
          Enum.map(cat_map, fn {category, parent_traits} ->
            {category,
             Enum.map(parent_traits, fn
               {id, _name, _order, _tags} when id == parent_id -> updated_parent_tuple
               other -> other
             end)}
          end)
        end)
        |> assign_tag_quality()
        |> assign_filtered_tag_display()
        |> push_event("animate_trait", %{
          trait_id: parent_id,
          delay_ms: 250,
          value: "update_pulse"
        })
    end
  end

  defp modal_skip_child(%{skip_exempt: true}), do: nil

  defp modal_skip_child(%{child_traits: children}) when is_list(children) do
    Enum.find(children, & &1.is_skipped_tag)
  end

  defp modal_skip_child(%{id: id}) when is_integer(id) do
    Traits.active_skipped_child(id)
  end

  defp modal_skip_child(_), do: nil

  defp displayed_tag_count(tag_display_map) do
    Enum.reduce(tag_display_map, 0, fn {_category, parents}, count ->
      count + length(parents)
    end)
  end

  defp requested_tag_status(%{"status" => status}) when status in ~w(yellow red), do: status
  defp requested_tag_status(_params), do: "all"

  defp status_pill_label("all"), do: "All"
  defp status_pill_label("confirmed"), do: "Confirmed"
  defp status_pill_label(status), do: String.capitalize(status)

  defp status_explanation("green", n), do: "#{n} #{tag_word(n)} in good shape."

  defp status_explanation("yellow", n),
    do: "#{n} #{tag_word(n)} that #{need_word(n)} review."

  defp status_explanation("red", n),
    do: "#{n} #{tag_word(n)} that #{need_word(n)} attention."

  defp status_explanation("neutral", n),
    do: "#{n} #{tag_word(n)} skipped or with no status."

  defp status_explanation("confirmed", n),
    do: "#{n} #{tag_word(n)} confirmed accurate despite suggestions."

  defp status_explanation(_, _), do: nil

  defp tag_word(1), do: "tag"
  defp tag_word(_), do: "tags"

  defp need_word(1), do: "needs"
  defp need_word(_), do: "need"

  defp assign_tag_quality(socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id
    assign(socket, :tag_quality, TagQuality.for_me_file(me_file_id))
  end

  defp assign_filtered_tag_display(socket) do
    tag_map = socket.assigns.me_file_tag_map_by_category_trait_tag

    terms =
      case TraitSearch.tokenize(socket.assigns.tag_search) do
        {:ok, _} -> MeFiles.search_fields_by_ids(displayed_trait_ids(tag_map))
        _ -> %{}
      end

    options = visible_tag_statuses(tag_map, socket.assigns.tag_quality)
    requested = socket.assigns.tag_status

    status =
      cond do
        requested in options ->
          requested

        requested in ~w(yellow red) and
            filter_tag_map_by_status(tag_map, requested, socket.assigns.tag_quality) != [] ->
          requested

        true ->
          "all"
      end

    filtered =
      tag_map
      |> filter_tag_map_by_search(socket.assigns.tag_search, terms)
      |> filter_tag_map_by_status(status, socket.assigns.tag_quality)

    socket
    |> assign(:tag_status, status)
    |> assign(:tag_status_options, options)
    |> assign(:tag_display_map, filtered)
    |> assign(
      :tag_match_notes,
      search_match_notes(filtered, socket.assigns.tag_search, terms)
    )
  end

  defp displayed_trait_ids(tag_categories) do
    tag_categories
    |> List.wrap()
    |> Enum.flat_map(fn
      {_category, parents} when is_list(parents) ->
        Enum.flat_map(parents, fn
          {id, _name, _order, tags} when is_list(tags) ->
            [id | Enum.map(tags, fn {child_id, _, _} -> child_id end)]

          _ ->
            []
        end)

      _ ->
        []
    end)
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  defp bump_tag_search_epoch(socket) do
    assign(socket, :tag_search_epoch, socket.assigns.tag_search_epoch + 1)
  end

  defp child_trait_ids_from_form_params(params) do
    params
    |> Map.get("child_trait_ids")
    |> List.wrap()
    |> Enum.flat_map(fn raw ->
      case Integer.parse(to_string(raw)) do
        {id, _} -> [id]
        :error -> []
      end
    end)
  end

  defp selected_child_trait_ids_from_map(me_file_tag_map_by_category_trait_tag, parent_trait_id) do
    me_file_tag_map_by_category_trait_tag
    |> Enum.find_value(fn {_category, parent_traits} ->
      Enum.find_value(parent_traits, fn
        {id, _name, _display_order, tags} when id == parent_trait_id ->
          Enum.map(tags, fn {child_id, _label, _order} -> child_id end)

        _ ->
          nil
      end)
    end) || []
  end
end
