defmodule QlariusWeb.Api.Admin.TraitCategoryArtworkController do
  use QlariusWeb, :controller

  alias Qlarius.YouData.{CategoryArtwork, TraitManager}
  alias QlariusWeb.Api.Admin.Responder

  def index(conn, %{"trait_category_id" => id}) do
    with {:ok, category} <- category(conn, id) do
      json(conn, %{
        trait_category_id: category.id,
        artwork: category.id |> CategoryArtwork.list() |> Enum.map(&artwork_json/1)
      })
    else
      {:error, reason} -> Responder.error(conn, reason)
    end
  end

  def put(conn, %{"trait_category_id" => id, "theme" => theme} = params) do
    with {:ok, category} <- category(conn, id),
         {:ok, bytes} <- upload(params["image"]),
         {:ok, artwork} <- CategoryArtwork.put(category, theme, bytes) do
      json(conn, artwork_json(artwork))
    else
      {:error, message} when is_binary(message) ->
        Responder.error(conn, {:upload_failed, "image", message})

      {:error, reason} ->
        Responder.error(conn, reason)
    end
  end

  def delete(conn, %{"trait_category_id" => id, "theme" => theme}) do
    with {:ok, category} <- category(conn, id),
         :ok <- CategoryArtwork.delete(category.id, theme) do
      json(conn, %{deleted: true, trait_category_id: category.id, theme: theme})
    else
      {:error, reason} -> Responder.error(conn, reason)
    end
  end

  defp category(conn, id) do
    case Integer.parse(id) do
      {id, ""} -> TraitManager.get_trait_category(conn.assigns.current_scope, id)
      _ -> {:error, :not_found}
    end
  end

  # Reads one byte past the limit, so an oversized file is refused unread.
  defp upload(%Plug.Upload{path: path}) do
    limit = CategoryArtwork.max_bytes() + 1

    case File.open(path, [:read, :binary, :raw], &:file.read(&1, limit)) do
      {:ok, {:ok, bytes}} -> {:ok, bytes}
      _ -> {:error, "image could not be read"}
    end
  end

  defp upload(_missing), do: {:error, "send the file as multipart field image"}

  defp artwork_json(artwork) do
    %{
      trait_category_id: artwork.trait_category_id,
      theme: artwork.theme,
      url: CategoryArtwork.url(artwork),
      content_type: artwork.content_type,
      width: artwork.width,
      height: artwork.height,
      byte_size: artwork.byte_size
    }
  end
end
