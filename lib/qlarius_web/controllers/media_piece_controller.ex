defmodule QlariusWeb.MediaPieceController do
  use QlariusWeb, :controller
  require Logger

  alias Qlarius.Sponster.Marketing
  alias Qlarius.Sponster.Ads.MediaPiece
  alias Qlarius.Accounts.Marketers

  @debug true

  plug :load_current_marketer

  defp load_current_marketer(conn, _opts) do
    current_marketer_id = get_session(conn, :current_marketer_id)
    scope = conn.assigns.current_scope

    current_marketer =
      if current_marketer_id do
        try do
          Marketers.get_marketer!(scope, current_marketer_id)
        rescue
          Ecto.NoResultsError -> nil
        end
      else
        nil
      end

    assign(conn, :current_marketer, current_marketer)
  end

  def index(conn, _params) do
    media_pieces =
      if conn.assigns.current_marketer do
        Marketing.list_media_pieces_for_marketer(conn.assigns.current_marketer.id)
      else
        []
      end

    render(conn, :index, media_pieces: media_pieces, debug: @debug)
  end

  def new(conn, _params) do
    changeset = Marketing.change_media_piece(%MediaPiece{})
    render(conn, :new, changeset: changeset, debug: @debug)
  end

  def create(conn, %{"media_piece" => media_piece_params}) do
    params_with_marketer =
      if conn.assigns.current_marketer do
        Map.put(media_piece_params, "marketer_id", conn.assigns.current_marketer.id)
      else
        media_piece_params
      end

    case Marketing.create_media_piece(params_with_marketer) do
      {:ok, _media_piece} ->
        conn
        |> put_flash(:info, "Media piece created successfully.")
        |> redirect(to: ~p"/marketer/media_old")

      {:error, %Ecto.Changeset{} = changeset} ->
        render(conn, :new, changeset: changeset, debug: @debug)

      {:error, {:upload_failed, field, message}} ->
        changeset =
          %MediaPiece{}
          |> Marketing.change_media_piece(without_uploads(media_piece_params))
          |> Ecto.Changeset.add_error(field, message)

        render(conn, :new, changeset: changeset, debug: @debug)
    end
  end

  def edit(conn, %{"id" => id}) do
    media_piece = Marketing.get_media_piece!(id)
    changeset = Marketing.change_media_piece(media_piece)

    render(conn, :edit,
      media_piece: media_piece,
      changeset: changeset,
      debug: true
    )
  end

  def update(conn, %{"id" => id, "media_piece" => media_piece_params}) do
    media_piece = Marketing.get_media_piece!(id)
    Logger.info("Updating media piece #{id} with params: #{inspect(media_piece_params)}")

    case Marketing.update_media_piece(media_piece, media_piece_params) do
      {:ok, _media_piece} ->
        conn
        |> put_flash(:info, "Media piece updated successfully.")
        |> redirect(to: ~p"/marketer/media_old")

      {:error, %Ecto.Changeset{} = changeset} ->
        Logger.error("Failed to update media piece #{id}. Errors: #{inspect(changeset.errors)}")

        render(conn, :edit,
          media_piece: media_piece,
          changeset: changeset,
          debug: @debug
        )

      {:error, {:age_gate_violation, details}} ->
        message = Qlarius.Sponster.Campaigns.AgeGate.format_error(details)

        changeset =
          media_piece
          |> Marketing.change_media_piece(without_uploads(media_piece_params))
          |> Ecto.Changeset.add_error(:ad_category_id, message)
          |> Map.put(:action, :update)

        conn
        |> put_flash(:error, message)
        |> render(:edit,
          media_piece: media_piece,
          changeset: changeset,
          debug: @debug
        )

      {:error, {:upload_failed, field, message}} ->
        Logger.error("Failed to update media piece #{id}. Upload error: #{message}")

        changeset =
          media_piece
          |> Marketing.change_media_piece(without_uploads(media_piece_params))
          |> Ecto.Changeset.add_error(field, message)

        render(conn, :edit,
          media_piece: media_piece,
          changeset: changeset,
          debug: @debug
        )
    end
  end

  defp without_uploads(params) do
    params
    |> Enum.reject(fn {_key, value} -> match?(%Plug.Upload{}, value) end)
    |> Map.new()
  end

  def delete(conn, %{"id" => id}) do
    media_piece = Marketing.get_media_piece!(id)
    {:ok, _media_piece} = Marketing.delete_media_piece(media_piece)

    conn
    |> put_flash(:info, "Media piece deleted successfully.")
    |> redirect(to: ~p"/marketer/media")
  end
end
