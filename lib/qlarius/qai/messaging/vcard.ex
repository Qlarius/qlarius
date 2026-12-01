defmodule Qlarius.Qai.Messaging.VCard do
  @moduledoc """
  Generates Qai's RFC-compatible vCard 3.0 contact card with embedded PNG photo
  so iOS Messages and Android Contacts render Qai's name and avatar natively.
  """

  alias Qlarius.Qai.Messaging

  @avatar_rel_path "static/images/qai_avatar.png"

  def filename, do: "Qai.vcf"

  def generate(opts \\ []) do
    phone = Keyword.get(opts, :phone_number) || Messaging.phone_number()
    url = Keyword.get(opts, :url) || public_url()
    photo_line = encoded_photo_line()

    tel_lines =
      if is_binary(phone) and phone != "",
        do: ["TEL;TYPE=CELL,VOICE:#{phone}"],
        else: []

    lines =
      [
        "BEGIN:VCARD",
        "VERSION:3.0",
        "N:;Qai;;;",
        "FN:Qai",
        "ORG:Qadabra",
        "TITLE:Your Qadabra AI Concierge"
      ] ++
        tel_lines ++
        [
          "URL:#{url}",
          "NOTE:Your personal Qadabra AI concierge. Text anytime about Sponster offers, your MeFile, or to adjust how often I reach out."
        ] ++
        List.wrap(photo_line) ++
        ["END:VCARD"]

    Enum.join(lines, "\r\n") <> "\r\n"
  end

  defp encoded_photo_line do
    path = Application.app_dir(:qlarius, Path.join("priv", @avatar_rel_path))

    case File.read(path) do
      {:ok, bytes} when byte_size(bytes) > 0 ->
        "PHOTO;ENCODING=b;TYPE=PNG:" <> Base.encode64(bytes)

      _ ->
        nil
    end
  end

  defp public_url do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}"
  end
end
