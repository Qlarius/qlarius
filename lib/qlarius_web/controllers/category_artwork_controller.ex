defmodule QlariusWeb.CategoryArtworkController do
  @moduledoc """
  Serves trait category artwork. The version comes from the bytes, so a URL
  never changes meaning and can be cached for good.
  """

  use QlariusWeb, :controller

  alias Qlarius.YouData.CategoryArtwork

  def show(conn, %{"category_id" => id, "theme" => theme, "version" => version}) do
    with {category_id, ""} <- Integer.parse(id),
         %{} = image <- CategoryArtwork.fetch(category_id, theme, version) do
      conn
      |> put_resp_content_type(image.content_type, nil)
      |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-security-policy", "default-src 'none'")
      |> send_resp(200, image.data)
    else
      _ -> send_resp(conn, 404, "")
    end
  end
end
