defmodule QlariusWeb.QaiLinkController do
  @moduledoc """
  Short public handoff links for Qai Messages (iMessage / RCS / SMS).

  Link-preview crawlers (Apple Messages, Android Messages, WhatsApp, Slack, etc.)
  receive a lightweight `200 OK` HTML page with Open Graph tags derived strictly
  from public catalog names (never private user data) so iMessage renders a clean
  tappable card instead of a raw query-string URL. Real browsers immediately
  `302` redirect into the target Qadabra page.
  """

  use QlariusWeb, :controller

  alias Phoenix.HTML
  alias Qlarius.Repo
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.Traits.Trait

  @preview_bot_regex ~r/facebookexternalhit|facebot|twitterbot|applebot|whatsapp|slackbot|discordbot|telegrambot|linkedinbot|pinterest|googlebot|bingpreview|embedly|vkshare|outbrain|quora|messagesviewservice|cfnetwork/i

  def trait(conn, %{"id" => raw_id}) do
    case parse_positive_int(raw_id) do
      {:ok, id} ->
        target = "/me_file_builder?trait_id=#{id}"

        meta =
          case Repo.get(Trait, id) do
            %Trait{trait_name: name} when is_binary(name) and name != "" ->
              %{
                title: "#{name} — MeFile Builder",
                description: "Tap to update your #{name} tags in Qadabra."
              }

            _ ->
              %{
                title: "MeFile Builder — Qadabra",
                description: "Tap to update your MeFile tags in Qadabra."
              }
          end

        respond_or_redirect(conn, target, meta)

      :error ->
        respond_or_redirect(conn, "/me_file_builder", %{
          title: "MeFile Builder — Qadabra",
          description: "Tap to update your MeFile tags in Qadabra."
        })
    end
  end

  def survey(conn, %{"id" => raw_id}) do
    case parse_positive_int(raw_id) do
      {:ok, id} ->
        target = "/me_file_builder?survey_id=#{id}"

        meta =
          case Repo.get(Survey, id) do
            %Survey{name: name} when is_binary(name) and name != "" ->
              %{
                title: "#{name} — MeFile Builder",
                description: "Tap to complete #{name} in Qadabra."
              }

            _ ->
              %{
                title: "MeFile Survey — Qadabra",
                description: "Tap to complete your survey in Qadabra."
              }
          end

        respond_or_redirect(conn, target, meta)

      :error ->
        respond_or_redirect(conn, "/me_file_builder", %{
          title: "MeFile Builder — Qadabra",
          description: "Tap to update your MeFile tags in Qadabra."
        })
    end
  end

  def warnings(conn, _params) do
    respond_or_redirect(conn, "/me_file?status=red", %{
      title: "Review MeFile Warnings — Qadabra",
      description: "Tap to review flagged tags in your MeFile."
    })
  end

  def review(conn, _params) do
    respond_or_redirect(conn, "/me_file?status=yellow", %{
      title: "Review MeFile Tags — Qadabra",
      description: "Tap to refresh or confirm tags in your MeFile."
    })
  end

  def ads(conn, _params) do
    respond_or_redirect(conn, "/ads", %{
      title: "Live Sponster Ads — Qadabra",
      description: "Tap to view your live Sponster offers in Qadabra."
    })
  end

  def mefile(conn, _params) do
    respond_or_redirect(conn, "/me_file_builder", %{
      title: "MeFile Builder — Qadabra",
      description: "Tap to update your MeFile tags in Qadabra."
    })
  end

  def connectors(conn, _params) do
    respond_or_redirect(conn, "/me_file/connectors", %{
      title: "Connect Your AI (MeCP) — Qadabra",
      description:
        "Link Qai & your MeFile to another AI on a private, need-to-know basis (do-not-remember by default)."
    })
  end

  def qai(conn, _params) do
    respond_or_redirect(conn, "/qai", %{
      title: "Chat with Qai — Qadabra",
      description: "Open Qai directly inside the Qadabra app."
    })
  end

  defp respond_or_redirect(conn, target_path, meta) do
    if link_preview_bot?(conn) do
      canonical_url = public_url(conn.request_path)
      icon_url = public_url("/images/qadabra_app_icon_512.png")
      title = html_escape(meta.title)
      description = html_escape(meta.description)
      escaped_url = html_escape(canonical_url)
      escaped_icon = html_escape(icon_url)
      escaped_target = html_escape(target_path)

      html_body = """
      <!DOCTYPE html>
      <html lang="en">
      <head>
        <meta charset="utf-8" />
        <title>#{title}</title>
        <meta name="description" content="#{description}" />
        <meta property="og:type" content="website" />
        <meta property="og:site_name" content="Qadabra" />
        <meta property="og:title" content="#{title}" />
        <meta property="og:description" content="#{description}" />
        <meta property="og:url" content="#{escaped_url}" />
        <meta property="og:image" content="#{escaped_icon}" />
        <meta property="og:image:width" content="512" />
        <meta property="og:image:height" content="512" />
        <meta name="twitter:card" content="summary" />
        <meta name="twitter:title" content="#{title}" />
        <meta name="twitter:description" content="#{description}" />
        <meta name="twitter:image" content="#{escaped_icon}" />
        <link rel="apple-touch-icon" href="#{escaped_icon}" />
      </head>
      <body>
        <p><a href="#{escaped_target}">#{title}</a></p>
      </body>
      </html>
      """

      conn
      |> put_resp_content_type("text/html", "utf-8")
      |> put_resp_header("cache-control", "public, max-age=300")
      |> send_resp(200, html_body)
    else
      redirect(conn, to: target_path)
    end
  end

  defp link_preview_bot?(conn) do
    ua =
      conn
      |> get_req_header("user-agent")
      |> List.first("")

    Regex.match?(@preview_bot_regex, ua)
  end

  defp parse_positive_int(raw) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} when n > 0 -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_positive_int(_), do: :error

  defp public_url(path) do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}#{path}"
  end

  defp html_escape(str) do
    str
    |> HTML.html_escape()
    |> HTML.safe_to_string()
  end
end
