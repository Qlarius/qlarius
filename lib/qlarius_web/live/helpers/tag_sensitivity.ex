defmodule QlariusWeb.Live.Helpers.TagSensitivity do
  import Ecto.Query
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Qlarius.Accounts.Acknowledgements
  alias Qlarius.Repo
  alias Qlarius.YouData.Traits
  alias Qlarius.YouData.Traits.Trait

  @birthdate_id -1
  @age_id 93

  def on_mount(:request_metadata, params, session, socket) do
    {:cont, socket} = QlariusWeb.GetUserIP.on_mount(:assign_ip, params, session, socket)

    agent =
      if is_nil(socket.parent_pid), do: Phoenix.LiveView.get_connect_info(socket, :user_agent)

    {:cont, assign(socket, :user_agent, agent)}
  end

  def scores_for([]), do: %{}

  def scores_for(parent_ids) do
    # The synthetic Birthdate card uses the Age score, as in signup.
    ids = if @birthdate_id in parent_ids, do: [@age_id | parent_ids], else: parent_ids

    scores =
      from(t in Trait, where: t.id in ^ids, select: {t.id, t.sensitivity_score})
      |> Repo.all()
      |> Map.new()

    Map.put(scores, @birthdate_id, Map.get(scores, @age_id, 0))
  end

  def check_editor(%{assigns: %{tag_modal_mode: "edit", trait_in_edit: %{id: id}}} = socket) do
    me_file_id = socket.assigns.current_scope.user.me_file.id
    assign(socket, :show_sensitivity_notice, Acknowledgements.notice_required?(me_file_id, id))
  end

  def check_editor(socket) do
    assign(socket, :show_sensitivity_notice, false)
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
    |> assign(:show_sensitivity_notice, true)
  end

  def start_tagging(
        %{assigns: %{show_modal: true, show_sensitivity_notice: true}} = socket,
        screen
      ) do
    scope = socket.assigns.current_scope

    metadata = %{ip: socket.assigns[:user_ip], user_agent: socket.assigns[:user_agent]}

    case Acknowledgements.record_notice(
           scope.user.me_file.id,
           scope.true_user.id,
           screen,
           metadata
         ) do
      {:ok, _row} ->
        assign(socket, :show_sensitivity_notice, false)

      {:error, _reason} ->
        put_flash(socket, :error, "Could not mark the notice as seen. Please try again.")
    end
  end

  def start_tagging(socket, _screen), do: socket
end
