defmodule QlariusWeb.Widgets.ContentController do
  use QlariusWeb, :controller

  alias Qlarius.Tiqit.Arcade.Arcade
  alias Qlarius.Widgets.Theme
  alias QlariusWeb.Widgets.EmbedQuery

  # This controller serves two contexts:
  # - /widgets/content/:id (embedded widget)
  # - /content/:id (main app)
  # The base_path is detected from the request path so that
  # fallback redirects stay within the correct context.
  def show(conn, %{"id" => id} = params) do
    piece = Arcade.get_content_piece!(id)
    embed = EmbedQuery.from(params)
    explicit = Theme.explicit(embed["force_theme"])
    base = if String.starts_with?(conn.request_path, "/widgets/"), do: "/widgets", else: ""

    force_theme =
      if base == "/widgets" do
        Theme.for_piece(piece.id, explicit)
      else
        explicit || "system"
      end

    group_id = piece.content_group_id || piece.content_group.id

    return_to =
      EmbedQuery.append("#{base}/arqade/group/#{group_id}?content_id=#{piece.id}", embed)

    conn = assign(conn, :widget_document_theme, Theme.widget_attr(base, force_theme))

    if tiqit = Arcade.get_valid_tiqit(conn.assigns.current_scope, piece) do
      render(conn, "show.html",
        content: piece,
        tiqit: tiqit,
        force_theme: force_theme,
        base_path: base,
        return_to: return_to
      )
    else
      conn
      |> put_flash(:error, "No active tiqits found for this content. Ready for fresh purchases.")
      |> redirect(to: return_to)
    end
  end
end
