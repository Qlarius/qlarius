defmodule QlariusWeb.Api.Admin.QaiGuideController do
  @moduledoc """
  Admin API for reviewing, editing, previewing, and syncing Qai's coaching
  playbook and reference guides (`qai_guides`).

  Guides can be addressed by either numeric `id` or `slug` on `:id` routes.
  Write operations support `dry_run: true`.
  """

  use QlariusWeb, :controller

  alias Qlarius.Qai.{Guide, Guides}
  alias Qlarius.Qai.Guides.Syncer
  alias Qlarius.Repo
  alias QlariusWeb.Api.Admin.Responder

  @writable_fields ~w(slug title summary body_markdown audience always_in_prompt published display_order)

  def index(conn, params) do
    guides =
      Guides.list_guides(
        search: params["search"] || params["q"] || "",
        audience: params["audience"],
        published: parse_optional_bool(params["published"]),
        always_in_prompt: parse_optional_bool(params["always_in_prompt"])
      )

    json(conn, %{
      count: length(guides),
      public_url_var: Guides.public_url_var_name(),
      public_guides_url: Guides.public_guides_url(),
      guides: Enum.map(guides, &guide_json/1)
    })
  end

  def show(conn, %{"id" => id_or_slug}) do
    case fetch_guide(id_or_slug) do
      {:ok, guide} -> json(conn, %{qai_guide: guide_json(guide)})
      {:error, reason} -> Responder.error(conn, reason)
    end
  end

  def revisions(conn, %{"id" => id_or_slug} = params) do
    limit =
      case Integer.parse(to_string(params["limit"] || "25")) do
        {n, ""} when n > 0 and n <= 100 -> n
        _ -> 25
      end

    revs =
      case fetch_guide(id_or_slug) do
        {:ok, guide} -> Guides.list_revisions(guide, limit: limit)
        {:error, :not_found} -> Guides.list_revisions(id_or_slug, limit: limit)
      end

    json(conn, %{
      count: length(revs),
      revisions: Enum.map(revs, &revision_json/1)
    })
  end

  def prompt_preview(conn, _params) do
    qai_guides = Guides.list_qai_guides()
    {always_on, on_demand} = Enum.split_with(qai_guides, & &1.always_in_prompt)

    json(conn, %{
      public_url_var: Guides.public_url_var_name(),
      public_guides_url: Guides.public_guides_url(),
      always_in_prompt_count: length(always_on),
      on_demand_count: length(on_demand),
      prompt_section: Guides.format_prompt_section()
    })
  end

  def create(conn, params) do
    attrs = extract_attrs(params)

    if Responder.dry_run?(params) do
      changeset = Guide.changeset(%Guide{}, attrs)

      if changeset.valid? do
        preview = Ecto.Changeset.apply_changes(changeset)
        json(conn, %{dry_run: true, result: "would_create", qai_guide: guide_json(preview)})
      else
        Responder.error(conn, changeset)
      end
    else
      case Guides.create_guide(attrs, actor_opts(conn)) do
        {:ok, guide} ->
          conn
          |> put_status(201)
          |> json(%{result: "created", qai_guide: guide_json(guide)})

        {:error, changeset} ->
          Responder.error(conn, changeset)
      end
    end
  end

  def update(conn, %{"id" => id_or_slug} = params) do
    attrs = extract_attrs(params)

    with {:ok, guide} <- fetch_guide(id_or_slug) do
      if Responder.dry_run?(params) do
        changeset = Guide.changeset(guide, attrs)

        if changeset.valid? do
          preview = Ecto.Changeset.apply_changes(changeset)

          json(conn, %{
            dry_run: true,
            result: "would_update",
            changes: Map.keys(changeset.changes) |> Enum.map(&Atom.to_string/1),
            qai_guide: guide_json(preview)
          })
        else
          Responder.error(conn, changeset)
        end
      else
        case Guides.update_guide(guide, attrs, actor_opts(conn)) do
          {:ok, updated} ->
            json(conn, %{result: "updated", qai_guide: guide_json(updated)})

          {:error, changeset} ->
            Responder.error(conn, changeset)
        end
      end
    else
      {:error, reason} -> Responder.error(conn, reason)
    end
  end

  def delete(conn, %{"id" => id_or_slug} = params) do
    with {:ok, guide} <- fetch_guide(id_or_slug) do
      if Responder.dry_run?(params) do
        json(conn, %{dry_run: true, result: "would_delete", qai_guide: guide_json(guide)})
      else
        case Guides.delete_guide(guide, actor_opts(conn)) do
          {:ok, deleted} ->
            json(conn, %{result: "deleted", qai_guide: guide_json(deleted)})

          {:error, changeset} ->
            Responder.error(conn, changeset)
        end
      end
    else
      {:error, reason} -> Responder.error(conn, reason)
    end
  end

  def sync(conn, params) do
    force? = params["force"] in [true, "true", "1"]

    case Syncer.sync_from_public_url([force: force?] ++ actor_opts(conn)) do
      {:ok, :not_configured} ->
        json(conn, %{
          status: "not_configured",
          public_url_var: Guides.public_url_var_name(),
          message: "QAI_PUBLIC_GUIDES_URL is not configured; nothing was synced."
        })

      {:ok, {:skipped, reason}} ->
        json(conn, %{
          status: "skipped",
          public_guides_url: Guides.public_guides_url(),
          reason: format_skip_reason(reason)
        })

      {:ok, :unchanged, guide} ->
        json(conn, %{
          status: "unchanged",
          qai_guide: guide_json(guide)
        })

      {:ok, :updated, guide} ->
        json(conn, %{
          status: "updated",
          qai_guide: guide_json(guide)
        })

      {:error, reason} ->
        Responder.error(conn, reason)
    end
  end

  defp fetch_guide(id_or_slug) when is_binary(id_or_slug) do
    trimmed = String.trim(id_or_slug)

    guide =
      case Integer.parse(trimmed) do
        {id, ""} when id > 0 -> Repo.get(Guide, id)
        _ -> Guides.get_guide_by_slug(trimmed)
      end

    case guide do
      %Guide{} = found -> {:ok, found}
      nil -> {:error, :not_found}
    end
  end

  defp extract_attrs(params) do
    source =
      case params["qai_guide"] do
        %{} = nested -> nested
        _ -> params
      end

    Map.take(source, @writable_fields)
  end

  defp parse_optional_bool(val) when val in [true, "true", "1"], do: true
  defp parse_optional_bool(val) when val in [false, "false", "0"], do: false
  defp parse_optional_bool(_), do: nil

  defp format_skip_reason({:http_status, status}), do: "http_#{status}"
  defp format_skip_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp format_skip_reason(reason), do: inspect(reason)

  defp actor_opts(conn) do
    user_id =
      case conn.assigns[:current_scope] do
        %{user: %{id: id}} -> id
        _ -> nil
      end

    [actor_type: "admin_api", actor_user_id: user_id]
  end

  defp revision_json(rev) do
    %{
      id: rev.id,
      qai_guide_id: rev.qai_guide_id,
      slug: rev.slug,
      action: rev.action,
      actor_type: rev.actor_type,
      actor_user_id: rev.actor_user_id,
      changed_fields: rev.changed_fields,
      previous_snapshot: rev.previous_snapshot,
      new_snapshot: rev.new_snapshot,
      inserted_at: rev.inserted_at
    }
  end

  defp guide_json(%Guide{} = g) do
    %{
      id: g.id,
      slug: g.slug,
      title: g.title,
      summary: g.summary,
      body_markdown: g.body_markdown,
      audience: g.audience,
      always_in_prompt: g.always_in_prompt,
      published: g.published,
      display_order: g.display_order,
      public_url: Guides.public_guide_url(g),
      source_url: g.source_url,
      source_content_hash: g.source_content_hash,
      last_synced_at: g.last_synced_at,
      inserted_at: g.inserted_at,
      updated_at: g.updated_at
    }
  end
end
