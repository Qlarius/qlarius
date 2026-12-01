defmodule QlariusWeb.QaiVCardController do
  use QlariusWeb, :controller

  alias Qlarius.Qai.Messaging.VCard

  def show(conn, _params) do
    vcard = VCard.generate()

    conn
    |> put_resp_content_type("text/vcard", "utf-8")
    |> put_resp_header("content-disposition", ~s(inline; filename="#{VCard.filename()}"))
    |> put_resp_header("cache-control", "public, max-age=3600")
    |> send_resp(200, vcard)
  end
end
