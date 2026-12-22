defmodule QlariusWeb.Live.Helpers.TagSensitivity do
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Qlarius.Accounts.Acknowledgements
  alias Qlarius.YouData.Traits

  def on_mount(:request_metadata, params, session, socket) do
    {:cont, socket} = QlariusWeb.GetUserIP.on_mount(:assign_ip, params, session, socket)

    agent =
      if is_nil(socket.parent_pid), do: Phoenix.LiveView.get_connect_info(socket, :user_agent)

    {:cont, assign(socket, :user_agent, agent)}
  end

  def check_editor(%{assigns: %{tag_modal_mode: "edit", trait_in_edit: %{id: id}}} = socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id
    required? = Acknowledgements.notice_required?(me_file_id, id)
    assign(socket, :sensitivity_prompt, if(required?, do: :notice))
  end

  def check_editor(socket) do
    assign(socket, :sensitivity_prompt, nil)
  end

  def blocked_save(socket, trait_id, selected_ids) do
    # The score may have changed since opening the sheet. Keep the submitted
    # selection, zip lookup and any suggestion context intact.
    {:ok, trait} = Traits.get_trait_with_full_survey_data!(trait_id)

    socket
    |> assign(:trait_in_edit, trait)
    |> assign(:selected_child_trait_ids, selected_ids)
    |> assign(:tag_modal_mode, "edit")
    |> assign(:show_modal, true)
    |> assign(:sensitivity_prompt, :notice)
  end

  def start_tagging(
        %{assigns: %{show_modal: true, sensitivity_prompt: :notice}} = socket,
        screen
      ) do
    scope = socket.assigns.current_scope
    metadata = %{ip: socket.assigns[:user_ip], user_agent: socket.assigns[:user_agent]}

    case Acknowledgements.record_acceptance(
           scope.user.me_file.id,
           scope.true_user.id,
           screen,
           metadata
         ) do
      {:ok, _row} ->
        assign(socket, :sensitivity_prompt, nil)

      {:error, _reason} ->
        put_flash(socket, :error, "Could not save that. Please try again.")
    end
  end

  def start_tagging(socket, _screen), do: socket
end
