defmodule Qlarius.Qai.Guides do
  @moduledoc """
  Knowledge base & coaching playbook for Qai (`get_qadabra_guide` + always-on
  coaching principles in Qai's system prompts), managed live from
  `/admin/qai_guides` and `/api/admin/qai_guides`.

  When a consumer-facing public doc is hosted externally (e.g. on `qadabra.co`),
  set the Global Variable `QAI_PUBLIC_GUIDES_URL` (either a single URL such as
  `https://qadabra.co/guides` or a template containing `{slug}` such as
  `https://qadabra.co/guides/{slug}` or `https://qadabra.co/guides\#{slug}`).
  If the variable is unset or invalid, public links are silently omitted.
  """

  import Ecto.Query
  require Logger

  alias Qlarius.Qai.{Guide, GuideRevision}
  alias Qlarius.Repo
  alias Qlarius.System, as: QlariusSystem

  @public_url_var "QAI_PUBLIC_GUIDES_URL"
  @snapshot_fields ~w(slug title summary body_markdown audience always_in_prompt published display_order source_url source_content_hash)a

  def public_url_var_name, do: @public_url_var

  def list_guides(opts \\ []) do
    search = opts |> Keyword.get(:search, "") |> to_string() |> String.trim()
    audience = Keyword.get(opts, :audience)
    published = Keyword.get(opts, :published)
    always_in_prompt = Keyword.get(opts, :always_in_prompt)

    Guide
    |> maybe_filter_audience(audience)
    |> maybe_filter_boolean(:published, published)
    |> maybe_filter_boolean(:always_in_prompt, always_in_prompt)
    |> maybe_filter_search(search)
    |> order_by([g], asc: g.display_order, asc: g.title)
    |> Repo.all()
  end

  def list_public_guides do
    from(g in Guide,
      where: g.published == true and g.audience == "public",
      order_by: [asc: g.display_order, asc: g.title]
    )
    |> Repo.all()
  end

  def list_qai_guides do
    from(g in Guide,
      where: g.published == true,
      order_by: [asc: g.display_order, asc: g.title]
    )
    |> Repo.all()
  end

  def list_revisions(guide_or_slug, opts \\ []) do
    limit = Keyword.get(opts, :limit, 25)

    query =
      case guide_or_slug do
        %Guide{id: id} ->
          from(r in GuideRevision, where: r.qai_guide_id == ^id)

        slug when is_binary(slug) ->
          from(r in GuideRevision, where: r.slug == ^Guide.slugify(slug))
      end

    query
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(^limit)
    |> Repo.all()
  end

  def get_guide!(id), do: Repo.get!(Guide, id)

  def get_guide_by_slug(slug) when is_binary(slug) do
    Repo.get_by(Guide, slug: Guide.slugify(slug))
  end

  def get_guide_by_slug(_), do: nil

  def create_guide(attrs, opts \\ []) do
    changeset =
      %Guide{}
      |> Guide.changeset(attrs)
      |> validate_total_always_in_prompt_budget(nil)

    with {:ok, guide} <- Repo.insert(changeset) do
      record_revision(
        guide,
        Keyword.get(opts, :action, "created"),
        nil,
        snapshot(guide),
        opts
      )

      {:ok, guide}
    end
  end

  def update_guide(%Guide{} = guide, attrs, opts \\ []) do
    prev = snapshot(guide)

    changeset =
      guide
      |> Guide.changeset(attrs)
      |> validate_total_always_in_prompt_budget(guide.id)

    with {:ok, updated} <- Repo.update(changeset) do
      next = snapshot(updated)
      changed = diff_fields(prev, next)

      if changed != [] or Keyword.get(opts, :action) == "synced" do
        record_revision(
          updated,
          Keyword.get(opts, :action, "updated"),
          prev,
          next,
          Keyword.put(opts, :changed_fields, changed)
        )
      end

      {:ok, updated}
    end
  end

  def delete_guide(%Guide{} = guide, opts \\ []) do
    prev = snapshot(guide)

    with {:ok, deleted} <- Repo.delete(guide) do
      record_revision(
        deleted,
        Keyword.get(opts, :action, "deleted"),
        prev,
        nil,
        opts
      )

      {:ok, deleted}
    end
  end

  def change_guide(%Guide{} = guide, attrs \\ %{}), do: Guide.changeset(guide, attrs)

  @doc """
  Reads the optional external consumer-facing guides URL from Global Variable
  `QAI_PUBLIC_GUIDES_URL`. Returns `nil` cleanly when unset, blank, or invalid.
  """
  def public_guides_url do
    case QlariusSystem.get_global_variable(@public_url_var) do
      raw when is_binary(raw) ->
        trimmed = String.trim(raw)

        case URI.parse(trimmed) do
          %URI{scheme: scheme, host: host}
          when scheme in ["http", "https"] and is_binary(host) and host != "" ->
            trimmed

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  @doc """
  Resolves the shareable external consumer URL for a published `"public"` guide
  using `QAI_PUBLIC_GUIDES_URL`. Supports either a single doc URL or a `{slug}`
  placeholder (e.g. `https://qadabra.co/guides/{slug}` or `...\#{slug}`).
  Returns `nil` when `QAI_PUBLIC_GUIDES_URL` is unset or the guide is `qai_only`.
  """
  def public_guide_url(%Guide{audience: "public", published: true, slug: slug}) do
    case public_guides_url() do
      nil ->
        nil

      base_url ->
        if String.contains?(base_url, "{slug}") do
          String.replace(base_url, "{slug}", slug)
        else
          base_url
        end
    end
  end

  def public_guide_url(_guide), do: nil

  @doc """
  Finds a published guide matching `query` (exact slug first, then case-insensitive
  substring match across slug, title, and summary) for Qai's `get_qadabra_guide` tool.
  """
  def lookup_for_qai(query) when is_binary(query) do
    trimmed = String.trim(query)
    guides = list_qai_guides()

    if trimmed == "" do
      {:index, guides}
    else
      slug_key = Guide.slugify(trimmed)
      down = String.downcase(trimmed)

      match =
        Enum.find(guides, &(&1.slug == slug_key)) ||
          Enum.find(guides, fn g ->
            String.contains?(String.downcase(g.title), down) or
              String.contains?(g.slug, down)
          end) ||
          Enum.find(guides, fn g ->
            tokens = String.split(down, ~r/[^a-z0-9]+/u, trim: true)
            haystack = String.downcase("#{g.slug} #{g.title} #{g.summary}")

            tokens != [] and
              Enum.any?(tokens, &(String.length(&1) >= 3 and String.contains?(haystack, &1)))
          end)

      case match do
        %Guide{} = guide -> {:ok, guide}
        nil -> {:not_found, guides}
      end
    end
  end

  def lookup_for_qai(_), do: {:index, list_qai_guides()}

  @doc """
  Formats the tool response for Qai's `get_qadabra_guide` tool. Fail-safe on DB
  errors so a guides lookup failure never crashes a Qai turn.
  """
  def format_tool_result(query, _opts \\ []) do
    case lookup_for_qai(query || "") do
      {:ok, guide} ->
        url_line =
          case public_guide_url(guide) do
            nil -> nil
            url -> "Public guide link to share if helpful: #{url}"
          end

        text =
          [
            "Guide: #{guide.title} (#{guide.slug})",
            if(guide.summary != "", do: "Summary: #{guide.summary}"),
            url_line,
            "",
            String.trim(guide.body_markdown)
          ]
          |> Enum.reject(&is_nil/1)
          |> Enum.join("\n")

        {text, false}

      {:index, guides} ->
        {format_guide_index(guides), false}

      {:not_found, guides} ->
        {"No guide matched #{inspect(query)}.\n\n" <> format_guide_index(guides), false}
    end
  rescue
    e ->
      Logger.error("Qai.Guides.format_tool_result failed: #{Exception.message(e)}")
      {"Qadabra guides are temporarily unavailable right now.", true}
  end

  @doc """
  Formats the prompt block injected into Qai's system prompts:
    1. Always-on coaching rules (`always_in_prompt: true` guides, bounded to
       `Guide.max_total_always_in_prompt_chars/0`)
    2. Compact topic index of all other published guides (fetched on demand via `get_qadabra_guide`)

  Fail-safe: rescues database/table errors and returns `nil` so a guides issue
  never prevents Qai from replying.
  """
  def format_prompt_section(_opts \\ []) do
    guides = list_qai_guides()
    {always_on, on_demand} = Enum.split_with(guides, & &1.always_in_prompt)

    always_block =
      case always_on do
        [] ->
          nil

        list ->
          body =
            list
            |> Enum.map_join("\n\n", fn g ->
              "### #{g.title}\n#{String.trim(g.body_markdown)}"
            end)
            |> String.slice(0, Guide.max_total_always_in_prompt_chars())

          "QAI COACHING PLAYBOOK (authoritative rules — follow strictly on every reply):\n#{body}"
      end

    index_block =
      case on_demand do
        [] ->
          nil

        list ->
          lines =
            Enum.map_join(list, "\n", fn g ->
              link_part =
                case public_guide_url(g) do
                  nil -> ""
                  url -> " (#{url})"
                end

              "- #{g.slug}: #{g.title} — #{g.summary}#{link_part}"
            end)

          public_note =
            if public_guides_url() do
              "Share a public guide link only when one is listed."
            else
              "Do not invent or guess an external help/FAQ URL (none is published yet)."
            end

          """
          QADABRA GUIDES & REFERENCE (call `get_qadabra_guide(topic: "<slug>")` when the user asks how Qadabra/MeFile/Sponster/privacy/MeCP works or wants best-practice advice; #{public_note}):
          #{lines}
          """
          |> String.trim()
      end

    [always_block, index_block]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      blocks -> Enum.join(blocks, "\n\n")
    end
  rescue
    e ->
      Logger.error("Qai.Guides.format_prompt_section failed: #{Exception.message(e)}")
      nil
  end

  def render_markdown(markdown) when is_binary(markdown) do
    case MDEx.to_html(markdown,
           extension: [strikethrough: true, table: true, autolink: true, tasklist: true]
         ) do
      {:ok, html} -> Phoenix.HTML.raw(html)
      {:error, _} -> markdown
    end
  end

  def render_markdown(_), do: ""

  defp validate_total_always_in_prompt_budget(changeset, exclude_id) do
    if changeset.valid? and
         Ecto.Changeset.get_field(changeset, :always_in_prompt) == true and
         Ecto.Changeset.get_field(changeset, :published) == true do
      body_len = String.length(Ecto.Changeset.get_field(changeset, :body_markdown) || "")

      other_len =
        from(g in Guide,
          where: g.published == true and g.always_in_prompt == true,
          select: {g.id, g.body_markdown}
        )
        |> Repo.all()
        |> Enum.reject(fn {id, _} -> id == exclude_id end)
        |> Enum.reduce(0, fn {_id, body}, acc -> acc + String.length(body || "") end)

      max_total = Guide.max_total_always_in_prompt_chars()

      if other_len + body_len > max_total do
        Ecto.Changeset.add_error(
          changeset,
          :body_markdown,
          "combined always_in_prompt guides cannot exceed #{max_total} characters (currently #{other_len} used by other guides)"
        )
      else
        changeset
      end
    else
      changeset
    end
  end

  defp record_revision(%Guide{} = guide, action, prev_snapshot, new_snapshot, opts) do
    changed =
      Keyword.get_lazy(opts, :changed_fields, fn ->
        diff_fields(prev_snapshot, new_snapshot)
      end)

    attrs = %{
      qai_guide_id: if(action == "deleted", do: nil, else: guide.id),
      slug: guide.slug,
      action: action,
      actor_type: Keyword.get(opts, :actor_type, "system"),
      actor_user_id: Keyword.get(opts, :actor_user_id),
      changed_fields: changed,
      previous_snapshot: prev_snapshot,
      new_snapshot: new_snapshot,
      inserted_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }

    case %GuideRevision{} |> GuideRevision.changeset(attrs) |> Repo.insert() do
      {:ok, rev} ->
        rev

      {:error, cs} ->
        Logger.warning("Failed to record qai_guide_revision: #{inspect(cs.errors)}")
        nil
    end
  end

  defp snapshot(%Guide{} = guide) do
    Map.new(@snapshot_fields, fn field -> {Atom.to_string(field), Map.get(guide, field)} end)
  end

  defp diff_fields(nil, %{} = next), do: Map.keys(next)
  defp diff_fields(%{} = prev, nil), do: Map.keys(prev)

  defp diff_fields(%{} = prev, %{} = next) do
    next
    |> Map.keys()
    |> Enum.filter(fn key -> Map.get(prev, key) != Map.get(next, key) end)
  end

  defp diff_fields(_, _), do: []

  defp format_guide_index([]), do: "No Qadabra guides are published yet."

  defp format_guide_index(guides) do
    lines =
      Enum.map_join(guides, "\n", fn g ->
        url_part =
          case public_guide_url(g) do
            nil -> ""
            url -> " | #{url}"
          end

        "- #{g.slug}: #{g.title} — #{g.summary}#{url_part}"
      end)

    "Available Qadabra guides (call get_qadabra_guide with a slug):\n#{lines}"
  end

  defp maybe_filter_audience(query, audience) when audience in ["public", "qai_only"] do
    where(query, [g], g.audience == ^audience)
  end

  defp maybe_filter_audience(query, _), do: query

  defp maybe_filter_boolean(query, field, value) when is_boolean(value) do
    where(query, [g], field(g, ^field) == ^value)
  end

  defp maybe_filter_boolean(query, _field, _), do: query

  defp maybe_filter_search(query, ""), do: query

  defp maybe_filter_search(query, search) do
    pattern = "%#{search}%"

    where(
      query,
      [g],
      ilike(g.title, ^pattern) or ilike(g.slug, ^pattern) or ilike(g.summary, ^pattern)
    )
  end
end
