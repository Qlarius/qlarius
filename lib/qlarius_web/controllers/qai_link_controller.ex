defmodule QlariusWeb.QaiLinkController do
  @moduledoc """
  Short public handoff links for Qai Messages (iMessage / RCS / SMS).

  Public `/go/*` routes always return a lightweight, cookie-free `200 OK` HTML
  page with `1200x630` Open Graph (`summary_large_image`) metadata derived
  strictly from public catalog names (never private user data), plus an
  immediate client-side redirect (`window.location.replace`) and tappable
  fallback link for humans. Avoiding User-Agent-sniffed `302` redirects ensures
  modern Apple Messages `LinkPresentation` (which uses a standard Safari UA
  with JavaScript disabled) always receives the rich link card.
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

  @default_og_image "/images/og/default.png"
  @og_image_width 1200
  @og_image_height 630

  def trait(conn, %{"id" => raw_id}) do
    case parse_positive_int(raw_id) do
      {:ok, id} ->
        target = "/me_file_builder?trait_id=#{id}"

        meta =
          case Repo.get(Trait, id) do
            %Trait{parent_trait_id: nil, sensitivity_score: 0, trait_name: name}
            when is_binary(name) and name != "" ->
              %{
                title: "#{name} — MeFile Builder",
                description: "Tap to update your #{name} tags in Qadabra.",
                image: "/images/og/mefile.png"
              }

            _ ->
              %{
                title: "MeFile Builder — Qadabra",
                description: "Tap to update your MeFile tags in Qadabra.",
                image: "/images/og/mefile.png"
              }
          end

        render_handoff(conn, target, meta)

      :error ->
        render_handoff(conn, "/me_file_builder", %{
          title: "MeFile Builder — Qadabra",
          description: "Tap to update your MeFile tags in Qadabra.",
          image: "/images/og/mefile.png"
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
                description: "Tap to complete #{name} in Qadabra.",
                image: "/images/og/mefile.png"
              }

            _ ->
              %{
                title: "MeFile Survey — Qadabra",
                description: "Tap to complete your survey in Qadabra.",
                image: "/images/og/mefile.png"
              }
          end

        render_handoff(conn, target, meta)

      :error ->
        render_handoff(conn, "/me_file_builder", %{
          title: "MeFile Builder — Qadabra",
          description: "Tap to update your MeFile tags in Qadabra.",
          image: "/images/og/mefile.png"
        })
    end
  end

  def warnings(conn, _params) do
    render_handoff(conn, "/me_file?status=red", %{
      title: "Review MeFile Warnings — Qadabra",
      description: "Tap to review flagged tags in your MeFile.",
      image: "/images/og/mefile.png"
    })
  end

  def review(conn, _params) do
    render_handoff(conn, "/me_file?status=yellow", %{
      title: "Review MeFile Tags — Qadabra",
      description: "Tap to refresh or confirm tags in your MeFile.",
      image: "/images/og/mefile.png"
    })
  end

  def ads(conn, _params) do
    render_handoff(conn, "/ads", %{
      title: "Live Sponster Ads — Qadabra",
      description: "Tap to view your live Sponster offers in Qadabra.",
      image: "/images/og/ads.png"
    })
  end

  def mefile(conn, _params) do
    render_handoff(conn, "/me_file_builder", %{
      title: "MeFile Builder — Qadabra",
      description: "Tap to update your MeFile tags in Qadabra.",
      image: "/images/og/mefile.png"
    })
  end

  def connectors(conn, _params) do
    render_handoff(conn, "/me_file/connectors", %{
      title: "Connect Your AI (MeCP) — Qadabra",
      description:
        "Link Qai & your MeFile to another AI on a private, need-to-know basis (do-not-remember by default).",
      image: "/images/og/connectors.png"
    })
  end

  def qai(conn, _params) do
    render_handoff(conn, "/qai", %{
      title: "Chat with Qai — Qadabra",
      description: "Open Qai directly inside the Qadabra app.",
      image: "/images/og/brand-qai.png"
    })
  end

  def connect(conn, _params) do
    render_handoff(conn, "/connect?return_to=/text/qai", %{
      title: "Sign in or Create Account — Qadabra",
      description: "Set up or sign in to your Qadabra account in under 2 minutes.",
      image: "/images/og/connect.png"
    })
  end

  def wallet(conn, _params) do
    render_handoff(conn, "/wallet", %{
      title: "My Wallet — Qadabra",
      description: "View your Qadabra wallet balance and recent activity.",
      image: "/images/og/wallet.png"
    })
  end

  def notifications(conn, _params) do
    render_handoff(conn, "/settings?setting=notifications", %{
      title: "Notifications — Qadabra",
      description: "Turn on alerts so you catch fresh Sponster ads right away.",
      image: @default_og_image
    })
  end

  def referrals(conn, _params) do
    render_handoff(conn, "/referrals", %{
      title: "Referrals — Qadabra",
      description: "Share your referral link and earn when friends collect Sponster ads.",
      image: "/images/og/brand-qadabra-crowd.png"
    })
  end

  def home(conn, _params) do
    render_handoff(conn, "/home", %{
      title: "Qadabra",
      description: "Open Qadabra and add it to your Home Screen for the best experience.",
      image: @default_og_image
    })
  end

  def signin(conn, %{"token" => token}) do
    conn = put_signin_security_headers(conn)

    signin_meta = default_signin_meta()
    peek = Accounts.peek_qai_signin_token(token)

    if link_preview_bot?(conn) do
      meta =
        case peek do
          {:ok, %{return_to: return_to}} -> signin_destination_meta(return_to)
          :error -> signin_meta
        end

      render_og_preview(conn, conn.request_path, meta, redirect?: false)
    else
      case peek do
        {:ok, %{user_id: user_id, return_to: return_to}} ->
          if already_signed_in_as?(conn, user_id) do
            redirect(conn, to: return_to)
          else
            conn
            |> put_layout(false)
            |> assign(:page_title, signin_meta.title)
            |> assign(:og_meta, build_og_meta(conn, signin_destination_meta(return_to)))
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
          |> assign(:og_meta, build_og_meta(conn, signin_meta))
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

  defp render_handoff(conn, target_path, meta) do
    conn
    |> put_resp_header("cache-control", "public, max-age=300")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("referrer-policy", "strict-origin-when-cross-origin")
    |> render_og_preview(target_path, meta, redirect?: true)
  end

  defp render_og_preview(conn, target_path, meta, opts) do
    og = build_og_meta(conn, meta)
    icon_url = public_url("/images/qadabra_app_icon_512.png")
    title = html_escape(og.title)
    description = html_escape(og.description)
    escaped_url = html_escape(og.url)
    escaped_image = html_escape(og.image)
    escaped_icon = html_escape(icon_url)
    escaped_target = html_escape(target_path)

    # Link preview fetchers (including Apple LinkPresentation's WKWebView) run
    # with JavaScript disabled, so they read the OG tags cleanly without
    # bouncing into an authenticated route. Real browsers execute the script
    # immediately and replace the history entry.
    redirect_script =
      if Keyword.get(opts, :redirect?, false) do
        "<script>window.location.replace(#{Jason.encode!(target_path)});</script>"
      else
        ""
      end

    html_body = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <title>#{title}</title>
      <meta name="description" content="#{description}" />
      <meta property="og:type" content="website" />
      <meta property="og:site_name" content="Qadabra" />
      <meta property="og:title" content="#{title}" />
      <meta property="og:description" content="#{description}" />
      <meta property="og:url" content="#{escaped_url}" />
      <meta property="og:image" content="#{escaped_image}" />
      <meta property="og:image:type" content="image/png" />
      <meta property="og:image:width" content="#{@og_image_width}" />
      <meta property="og:image:height" content="#{@og_image_height}" />
      <meta name="twitter:card" content="summary_large_image" />
      <meta name="twitter:title" content="#{title}" />
      <meta name="twitter:description" content="#{description}" />
      <meta name="twitter:image" content="#{escaped_image}" />
      <link rel="apple-touch-icon" href="#{escaped_icon}" />
    </head>
    <body>
      #{redirect_script}
      <p><a href="#{escaped_target}">#{title}</a></p>
    </body>
    </html>
    """

    conn
    |> put_resp_content_type("text/html", "utf-8")
    |> send_resp(200, html_body)
  end

  defp build_og_meta(conn, meta) do
    image_path = Map.get(meta, :image) || @default_og_image

    %{
      title: meta.title,
      description: meta.description,
      url: public_url(conn.request_path),
      image: public_url(image_path)
    }
  end

  defp put_signin_security_headers(conn) do
    conn
    |> put_resp_header("cache-control", "no-store, private")
    |> put_resp_header("referrer-policy", "no-referrer")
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

  defp default_signin_meta do
    %{
      title: "Sign in to Qadabra",
      description: "Tap to continue to Qadabra from Qai Messages.",
      image: "/images/og/connect.png"
    }
  end

  defp signin_destination_meta(return_to) do
    case return_to do
      "/ads" <> _ ->
        %{
          title: "Live Sponster Ads — Qadabra",
          description: "Tap to view your live Sponster offers in Qadabra.",
          image: "/images/og/ads.png"
        }

      "/wallet" <> _ ->
        %{
          title: "My Wallet — Qadabra",
          description: "View your Qadabra wallet balance and recent activity.",
          image: "/images/og/wallet.png"
        }

      "/me_file/connectors" <> _ ->
        %{
          title: "Connect Your AI (MeCP) — Qadabra",
          description:
            "Link Qai & your MeFile to another AI on a private, need-to-know basis (do-not-remember by default).",
          image: "/images/og/connectors.png"
        }

      "/me_file_builder" <> _ ->
        %{
          title: "MeFile Builder — Qadabra",
          description: "Tap to update your MeFile tags in Qadabra.",
          image: "/images/og/mefile.png"
        }

      "/me_file" <> _ ->
        %{
          title: "MeFile Builder — Qadabra",
          description: "Tap to update your MeFile tags in Qadabra.",
          image: "/images/og/mefile.png"
        }

      "/referrals" <> _ ->
        %{
          title: "Referrals — Qadabra",
          description: "Share your referral link and earn when friends collect Sponster ads.",
          image: "/images/og/brand-qadabra-crowd.png"
        }

      "/settings" <> _ ->
        %{
          title: "Notifications — Qadabra",
          description: "Turn on alerts so you catch fresh Sponster ads right away.",
          image: @default_og_image
        }

      "/home" <> _ ->
        %{
          title: "Qadabra",
          description: "Open Qadabra and add it to your Home Screen for the best experience.",
          image: @default_og_image
        }

      "/qai" <> _ ->
        %{
          title: "Chat with Qai — Qadabra",
          description: "Open Qai directly inside the Qadabra app.",
          image: "/images/og/brand-qai.png"
        }

      _ ->
        default_signin_meta()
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
