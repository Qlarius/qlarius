defmodule Qlarius.Qai.Guides.Syncer do
  @moduledoc """
  Fetches the optional external consumer-facing Qadabra guide configured via the
  `QAI_PUBLIC_GUIDES_URL` Global Variable using `SafeFetch` (HTTPS only, public
  IPs only, redirect/size/time capped), detects content changes via SHA-256,
  and digests updates into the `public-guide-digest` row in `qai_guides`.

  Synced digests are always kept out of `always_in_prompt` and saved as
  unpublished drafts (`published: false`) on creation/update so an admin can
  review and approve external content before Qai speaks from it.

  When `QAI_PUBLIC_GUIDES_URL` is unset, blank, invalid, returns 404, or is
  temporarily unreachable, this module silently skips without raising or
  overwriting existing guides.
  """

  require Logger

  alias Qlarius.AdminApi.SafeFetch
  alias Qlarius.Qai.{Guide, Guides, Router}

  @digest_slug "public-guide-digest"
  @digest_title "Public Qadabra Guide (Synced Digest)"
  @digest_summary "Auto-synced digest of the official public consumer guide on qadabra.co."
  @max_fallback_chars 4_000
  @max_fetch_bytes 1 * 1024 * 1024

  def digest_slug, do: @digest_slug

  @doc """
  Checks `QAI_PUBLIC_GUIDES_URL` and updates `public-guide-digest` when content
  has changed.

  Options:
    * `:url` — override URL (defaults to `Guides.public_guides_url/0`)
    * `:force` — re-digest even if the SHA-256 content hash matches (default `false`)
    * `:fetcher` — `fn url -> {:ok, %{status: int, headers: map, body: bin}} | {:error, term}`
    * `:summarizer` — `fn text, opts -> {:ok, markdown} | {:error, term}`
    * `:actor_type` — revision actor label (default `"syncer"`)
    * `:actor_user_id` — optional admin user id when triggered manually
  """
  def sync_from_public_url(opts \\ []) do
    url = resolve_fetch_url(Keyword.get(opts, :url))

    if is_nil(url) do
      {:ok, :not_configured}
    else
      fetcher = Keyword.get(opts, :fetcher, &default_fetch/1)
      summarizer = Keyword.get(opts, :summarizer, &default_summarize/2)
      force? = Keyword.get(opts, :force, false)

      case safe_fetch(fetcher, url) do
        {:ok, %{status: status, body: body} = resp} when status in 200..299 and is_binary(body) ->
          content_type = extract_content_type(Map.get(resp, :headers, %{}))
          extracted = extract_readable_text(body, content_type)

          if extracted == "" do
            Logger.info("Qai public guide sync skipped: empty content at #{url}")
            {:ok, {:skipped, :empty_content}}
          else
            upsert_if_changed(url, extracted, summarizer, force?, opts)
          end

        {:ok, %{status: status}} ->
          Logger.info("Qai public guide sync skipped: HTTP #{status} from #{url}")
          {:ok, {:skipped, {:http_status, status}}}

        {:error, reason} ->
          Logger.info("Qai public guide sync skipped: #{inspect(reason)} for #{url}")
          {:ok, {:skipped, reason}}
      end
    end
  end

  @doc """
  Extracts clean readable text from HTML (stripping scripts, styles, nav,
  headers, and footers) or returns normalized text directly for Markdown / plain
  text responses.
  """
  def extract_readable_text(body, content_type \\ "text/html") when is_binary(body) do
    if String.contains?(content_type, "html") and String.contains?(body, "<") do
      case Floki.parse_document(body) do
        {:ok, document} ->
          root =
            case Floki.find(document, "main") do
              [] ->
                case Floki.find(document, "article") do
                  [] -> document
                  articles -> articles
                end

              mains ->
                mains
            end

          root
          |> Floki.filter_out("script")
          |> Floki.filter_out("style")
          |> Floki.filter_out("noscript")
          |> Floki.filter_out("nav")
          |> Floki.filter_out("footer")
          |> Floki.filter_out("header")
          |> Floki.filter_out("svg")
          |> Floki.text(sep: "\n")
          |> normalize_whitespace()

        {:error, _} ->
          normalize_whitespace(body)
      end
    else
      normalize_whitespace(body)
    end
  end

  defp upsert_if_changed(url, extracted, summarizer, force?, opts) do
    hash = :crypto.hash(:sha256, extracted) |> Base.encode16(case: :lower)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    existing = Guides.get_guide_by_slug(@digest_slug)

    revision_opts = [
      action: "synced",
      actor_type: Keyword.get(opts, :actor_type, "syncer"),
      actor_user_id: Keyword.get(opts, :actor_user_id)
    ]

    if not force? and match?(%Guide{source_url: ^url, source_content_hash: ^hash}, existing) do
      {:ok, updated} = Guides.update_guide(existing, %{last_synced_at: now}, [])
      {:ok, :unchanged, updated}
    else
      {body_markdown, digest_mode} =
        case summarizer.(extracted, source_url: url) do
          {:ok, digest} when is_binary(digest) and digest != "" ->
            {String.slice(String.trim(digest), 0, Guide.max_body_chars()), :digested}

          _ ->
            {fallback_digest(extracted), :raw_fallback}
        end

      # Synced external content is always saved as an unpublished draft for
      # admin review/approval and is never placed in always_in_prompt.
      attrs = %{
        slug: @digest_slug,
        title: (existing && existing.title) || @digest_title,
        summary: (existing && existing.summary != "" && existing.summary) || @digest_summary,
        body_markdown: body_markdown,
        audience: "public",
        always_in_prompt: false,
        published: false,
        display_order: (existing && existing.display_order) || 5,
        source_url: url,
        source_content_hash: hash,
        last_synced_at: now
      }

      result =
        case existing do
          nil -> Guides.create_guide(attrs, revision_opts)
          guide -> Guides.update_guide(guide, attrs, revision_opts)
        end

      case result do
        {:ok, guide} ->
          Logger.info(
            "Qai public guide synced as draft for review: slug=#{guide.slug} mode=#{digest_mode} chars=#{String.length(body_markdown)} hash=#{String.slice(hash, 0, 12)}"
          )

          {:ok, :updated, guide}

        {:error, changeset} ->
          {:error, changeset}
      end
    end
  end

  defp resolve_fetch_url(nil) do
    case Guides.public_guides_url() do
      nil -> nil
      url -> strip_slug_placeholder(url)
    end
  end

  defp resolve_fetch_url(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    case URI.parse(trimmed) do
      %URI{scheme: "https", host: host} when is_binary(host) and host != "" ->
        strip_slug_placeholder(trimmed)

      _ ->
        nil
    end
  end

  defp resolve_fetch_url(_), do: nil

  defp strip_slug_placeholder(url) do
    url
    |> String.replace("/" <> "{slug}", "")
    |> String.replace("#" <> "{slug}", "")
    |> String.replace("{slug}", "")
  end

  defp safe_fetch(fetcher, url) do
    fetcher.(url)
  rescue
    e -> {:error, {:exception, Exception.message(e)}}
  end

  defp default_fetch(url) do
    SafeFetch.fetch_text(url,
      max_bytes: @max_fetch_bytes,
      timeout: 10_000,
      user_agent: "Qlarius-Qai-GuideSync/1.0"
    )
  end

  defp default_summarize(text, opts) do
    if Router.configured?() do
      Router.digest_guide(text, opts)
    else
      {:error, :not_configured}
    end
  end

  defp fallback_digest(text) do
    if String.length(text) > @max_fallback_chars do
      String.slice(text, 0, @max_fallback_chars) <> "\n\n_(Truncated extract from public guide.)_"
    else
      text
    end
  end

  defp extract_content_type(headers) when is_map(headers) do
    headers
    |> Enum.find_value("text/html", fn {k, v} ->
      if String.downcase(to_string(k)) == "content-type" do
        v |> List.wrap() |> List.first() |> to_string() |> String.downcase()
      end
    end)
  end

  defp extract_content_type(_), do: "text/html"

  defp normalize_whitespace(text) do
    text
    |> String.replace(~r/\r\n?/, "\n")
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.chunk_by(&(&1 == ""))
    |> Enum.flat_map(fn
      ["" | _] -> [""]
      lines -> lines
    end)
    |> Enum.join("\n")
    |> String.trim()
  end
end
