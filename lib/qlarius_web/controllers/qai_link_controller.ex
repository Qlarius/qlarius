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
  alias Qlarius.Accounts
  alias Qlarius.Accounts.UserToken
  alias Qlarius.Repo
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.Traits.Trait
  alias QlariusWeb.UserAuth

  @preview_bot_regex ~r/facebookexternalhit|facebot|twitterbot|applebot|whatsapp|slackbot|discordbot|telegrambot|linkedinbot|pinterest|googlebot|bingpreview|embedly|vkshare|outbrain|quora|messagesviewservice|linkpresentation|cfnetwork/i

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

  def connect(conn, _params) do
    respond_or_redirect(conn, "/connect", %{
      title: "Sign in or Create Account — Qadabra",
      description: "Set up or sign in to your Qadabra account in under 2 minutes."
    })
  end

  def wallet(conn, _params) do
    respond_or_redirect(conn, "/wallet", %{
      title: "My Wallet — Qadabra",
      description: "View your Qadabra wallet balance and recent activity."
    })
  end

  def notifications(conn, _params) do
    respond_or_redirect(conn, "/settings?setting=notifications", %{
      title: "Notifications — Qadabra",
      description: "Turn on alerts so you catch fresh Sponster ads right away."
    })
  end

  def referrals(conn, _params) do
    respond_or_redirect(conn, "/referrals", %{
      title: "Referrals — Qadabra",
      description: "Share your referral link and earn when friends collect Sponster ads."
    })
  end

  def home(conn, _params) do
    respond_or_redirect(conn, "/home", %{
      title: "Qadabra",
      description: "Open Qadabra and add it to your Home Screen for the best experience."
    })
  end

  def signin(conn, %{"token" => token}) do
    conn = put_signin_security_headers(conn)

    if link_preview_bot?(conn) do
      render_og_preview(conn, "/connect", %{
        title: "Sign in to Qadabra",
        description: "Tap to continue to Qadabra from Qai Messages."
      })
    else
      case Accounts.peek_qai_signin_token(token) do
        {:ok, %{user_id: user_id, return_to: return_to}} ->
          if already_signed_in_as?(conn, user_id) do
            redirect(conn, to: return_to)
          else
            conn
            |> put_layout(false)
            |> assign(:page_title, "Sign in to Qadabra")
            |> render(:signin,
              token: token,
              cta_label: signin_cta_label(return_to),
              validity_minutes: UserToken.qai_signin_validity_in_minutes()
            )
          end

        :error ->
          conn
          |> put_layout(false)
          |> assign(:page_title, "Sign-in link expired")
          |> render(:signin_expired)
      end
    end
  end

  def confirm_signin(conn, %{"token" => token}) do
    conn = put_signin_security_headers(conn)

    case Accounts.consume_qai_signin_token(token) do
      {:ok, user, return_to} ->
        conn
        |> put_session(:user_return_to, return_to)
        |> UserAuth.log_in_user(user, %{"remember_me" => "true"})

      :error ->
        conn
        |> put_flash(
          :error,
          "That sign-in link has expired or was already used. Text \"sign in\" to Qai for a fresh link, or sign in below."
        )
        |> redirect(to: ~p"/connect")
    end
  end

  defp respond_or_redirect(conn, target_path, meta) do
    if link_preview_bot?(conn) do
      render_og_preview(conn, target_path, meta)
    else
      redirect(conn, to: target_path)
    end
  end

  defp render_og_preview(conn, target_path, meta) do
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
    |> maybe_put_public_preview_cache()
    |> send_resp(200, html_body)
  end

  defp put_signin_security_headers(conn) do
    conn
    |> put_resp_header("cache-control", "no-store, private")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  defp maybe_put_public_preview_cache(conn) do
    if get_resp_header(conn, "cache-control") == [] do
      put_resp_header(conn, "cache-control", "public, max-age=300")
    else
      conn
    end
  end

  defp already_signed_in_as?(conn, user_id) do
    case conn.assigns[:current_scope] do
      %{true_user: %{id: ^user_id}} -> true
      %{user: %{id: ^user_id}} -> true
      _ -> false
    end
  end

  defp signin_cta_label("/ads" <> _), do: "Continue to Sponster Ads"
  defp signin_cta_label("/me_file/connectors" <> _), do: "Continue to AI Connectors"
  defp signin_cta_label("/me_file" <> _), do: "Continue to MeFile"
  defp signin_cta_label("/qai" <> _), do: "Continue to Qai"
  defp signin_cta_label("/wallet" <> _), do: "Continue to Wallet"
  defp signin_cta_label("/referrals" <> _), do: "Continue to Referrals"
  defp signin_cta_label("/settings" <> _), do: "Continue to Settings"
  defp signin_cta_label(_), do: "Continue to Qadabra"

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
