defmodule QlariusWeb.Api.Admin.AgentGuideController do
  @moduledoc """
  Serves the written how-to an AI agent reads before calling the admin API.
  """

  use QlariusWeb, :controller

  alias QlariusWeb.Api.Admin.Responder

  @version "2026-12-29.1"
  @guides_dir Path.expand("../../../../../priv/agent_guides", __DIR__)
  @topics ~w(overview creators content_groups traits ad_categories campaigns promo_sequences qai_guides)

  for topic <- @topics do
    @external_resource Path.join(@guides_dir, "#{topic}.md")
  end

  @guides Map.new(@topics, fn topic ->
            {topic, File.read!(Path.join(@guides_dir, "#{topic}.md"))}
          end)

  @endpoints [
    %{method: "GET", path: "/api/admin/agent_guide", purpose: "This guide"},
    %{
      method: "GET",
      path: "/api/admin/creators",
      purpose: "Creators, their recipients, and catalogs"
    },
    %{
      method: "POST",
      path: "/api/admin/creators",
      purpose: "Create a creator and its primary recipient"
    },
    %{method: "GET", path: "/api/admin/creators/:id", purpose: "One creator"},
    %{
      method: "PATCH",
      path: "/api/admin/creators/:id",
      purpose: "Update a creator and its primary recipient"
    },
    %{
      method: "GET",
      path: "/api/admin/creators/:id/embeds",
      purpose: "Widget paths for each recipient"
    },
    %{
      method: "GET",
      path: "/api/admin/creators/:id/recipients",
      purpose: "Recipients for a creator"
    },
    %{
      method: "POST",
      path: "/api/admin/creators/:id/recipients",
      purpose: "Add a recipient under a creator"
    },
    %{
      method: "PATCH",
      path: "/api/admin/creators/:id/recipients/:recipient_id",
      purpose: "Update a creator's recipient"
    },
    %{
      method: "POST",
      path: "/api/admin/creators/:id/recipients/:recipient_id/archive",
      purpose: "Archive a recipient"
    },
    %{
      method: "DELETE",
      path: "/api/admin/creators/:id/recipients/:recipient_id",
      purpose: "Delete a recipient with no ledger activity"
    },
    %{method: "GET", path: "/api/admin/creators/:id/catalogs", purpose: "Catalogs for a creator"},
    %{method: "POST", path: "/api/admin/creators/:id/catalogs", purpose: "Create a catalog"},
    %{
      method: "GET",
      path: "/api/admin/recipients",
      purpose: "Recipients, filter with recipient_type_id"
    },
    %{
      method: "POST",
      path: "/api/admin/recipients",
      purpose: "Create a recipient with no creator"
    },
    %{method: "PATCH", path: "/api/admin/recipients/:id", purpose: "Update a recipient"},
    %{
      method: "GET",
      path: "/api/admin/promo_sequences",
      purpose: "Promotional banner sequences for the embed carousel"
    },
    %{
      method: "POST",
      path: "/api/admin/promo_sequences",
      purpose: "Create a promo sequence"
    },
    %{
      method: "PATCH",
      path: "/api/admin/promo_sequences/:id",
      purpose: "Update a promo sequence, including its bounce image"
    },
    %{
      method: "POST",
      path: "/api/admin/promo_sequences/:id/slides",
      purpose: "Add a wide or narrow slide"
    },
    %{
      method: "POST",
      path: "/api/admin/promo_sequences/:id/slides/reorder",
      purpose: "Reorder one track"
    },
    %{method: "GET", path: "/api/admin/catalogs/:id", purpose: "One catalog"},
    %{method: "PATCH", path: "/api/admin/catalogs/:id", purpose: "Update a catalog"},
    %{
      method: "DELETE",
      path: "/api/admin/catalogs/:id",
      purpose: "Delete a catalog with no groups"
    },
    %{
      method: "POST",
      path: "/api/admin/catalogs/:id/content_groups",
      purpose: "Create a content group"
    },
    %{method: "GET", path: "/api/admin/content_groups/:id", purpose: "One content group"},
    %{
      method: "PATCH",
      path: "/api/admin/content_groups/:id",
      purpose:
        "Update a content group. show_piece_thumbnails turns episode images on in the Arqade widget"
    },
    %{
      method: "DELETE",
      path: "/api/admin/content_groups/:id",
      purpose: "Delete a group with no pieces"
    },
    %{method: "GET", path: "/api/admin/content_groups/:id/pieces", purpose: "Pieces in a group"},
    %{method: "POST", path: "/api/admin/content_groups/:id/pieces", purpose: "Create a piece"},
    %{
      method: "POST",
      path: "/api/admin/content_groups/:id/pieces/reorder",
      purpose: "Set piece order"
    },
    %{method: "PATCH", path: "/api/admin/content_pieces/:id", purpose: "Update a piece"},
    %{method: "POST", path: "/api/admin/content_pieces/:id/archive", purpose: "Archive a piece"},
    %{
      method: "POST",
      path: "/api/admin/content_pieces/:id/unarchive",
      purpose: "Unarchive a piece"
    },
    %{
      method: "DELETE",
      path: "/api/admin/content_pieces/:id",
      purpose: "Delete a piece that has no purchases"
    },
    %{
      method: "GET",
      path: "/api/admin/tiqit_classes",
      purpose: "Read tiqit classes for one catalog, group, or piece"
    },
    %{
      method: "POST",
      path: "/api/admin/tiqit_classes",
      purpose: "Create one tiqit price (dry_run supported)"
    },
    %{
      method: "PATCH",
      path: "/api/admin/tiqit_classes/:id",
      purpose: "Change one tiqit price (dry_run supported)"
    },
    %{
      method: "DELETE",
      path: "/api/admin/tiqit_classes/:id",
      purpose: "Delete one tiqit price, or skip it when a gift still references it"
    },
    %{
      method: "POST",
      path: "/api/admin/tiqit_classes/bulk",
      purpose: "Apply price ops or a price grid in one transaction. dry_run supported."
    },
    %{
      method: "GET",
      path: "/api/admin/youtube/preview",
      purpose: "Preview a YouTube channel or playlist"
    },
    %{
      method: "POST",
      path: "/api/admin/content_groups/youtube_imports",
      purpose: "Import a YouTube channel or playlist"
    },
    %{
      method: "GET",
      path: "/api/admin/content_groups?catalog_id=",
      purpose: "Content groups in a catalog"
    },
    %{
      method: "GET",
      path: "/api/admin/rss/preview?feed_url=",
      purpose: "Read a podcast feed: channel, seasons, items"
    },
    %{
      method: "POST",
      path: "/api/admin/content_groups/rss_imports",
      purpose: "Import a feed (or one season of it) as a content group"
    },
    %{
      method: "POST",
      path: "/api/admin/content_groups/packs",
      purpose: "Create or update a content group from an agent-built pack"
    },
    %{
      method: "POST",
      path: "/api/admin/content_groups/:id/sync",
      purpose:
        "Re-read a group's stored feed and add new episodes; body {\"reorder\": true} also puts the group in episode order"
    },
    %{
      method: "POST",
      path: "/api/admin/traits/design_packs",
      purpose: "Create or reform a parent trait with children and survey"
    },
    %{
      method: "PATCH",
      path: "/api/admin/traits/:id",
      purpose:
        "Update a trait. Parent sensitivity_score: 0 Everyday, 1 Personal, 2 Very personal. Describes how private a tag may feel, not its protection."
    },
    %{
      method: "GET",
      path: "/api/admin/trait_categories/:id/artwork",
      purpose: "Artwork stored for a category, by theme"
    },
    %{
      method: "PUT",
      path: "/api/admin/trait_categories/:id/artwork/:theme",
      purpose:
        "Add or replace category artwork. Multipart field image, square PNG or WebP. Theme is light or dark."
    },
    %{
      method: "DELETE",
      path: "/api/admin/trait_categories/:id/artwork/:theme",
      purpose:
        "Remove one theme's artwork. The other theme's image then serves both; with none, cards are text only."
    },
    %{
      method: "GET",
      path: "/api/admin/traits_catalog",
      purpose: "Active traits for planning targeting. No conflict links"
    },
    %{
      method: "GET",
      path: "/api/admin/traits_catalog_with_relationships",
      purpose: "The trait catalog plus exclusive_child_ids from conflict links"
    },
    %{
      method: "GET",
      path: "/api/admin/trait_search?q=&scope=builder|all",
      purpose: "Ranked trait search as the Builder (builder, top 15) or Qai (all, top 10) sees it"
    },
    %{
      method: "GET",
      path: "/api/admin/traits/integrity_report?skip_rate_threshold=",
      purpose: "Read-only catalog checks, including skip rates. Nothing is written."
    },
    %{
      method: "GET",
      path: "/api/admin/trait_relationships?trait_id=&parent_id=&type=conflicts|requires",
      purpose: "Links touching a trait, or the links among one parent's children"
    },
    %{
      method: "POST",
      path: "/api/admin/trait_relationships",
      purpose: "Add a conflicts or requires link between two traits"
    },
    %{
      method: "POST",
      path: "/api/admin/trait_relationships/bulk",
      purpose: "Create and delete links in one transaction. One write. dry_run supported."
    },
    %{
      method: "PATCH",
      path: "/api/admin/trait_relationships/:id",
      purpose: "Change a link's note or type in place"
    },
    %{
      method: "DELETE",
      path: "/api/admin/trait_relationships/:id",
      purpose: "Remove one trait relationship"
    },
    %{
      method: "POST",
      path: "/api/admin/traits/:id/children/:child_id/make_exclusive",
      purpose: "Add conflicts between one child and each of its siblings"
    },
    %{
      method: "POST",
      path: "/api/admin/traits/:id/children/:child_id/unmake_exclusive",
      purpose: "Remove sibling conflicts for one child"
    },
    %{
      method: "PATCH",
      path: "/api/admin/traits/bulk_rules",
      purpose:
        "Set count, freshness, skip_exempt, nudge_text, and Builder card text (builder_headline, builder_description, builder_enabled) on many parents. One write. dry_run supported. No skip is inserted."
    },
    %{
      method: "PATCH",
      path: "/api/admin/traits/bulk_search_terms",
      purpose: "Replace search terms on many traits. One write. No skip is inserted."
    },
    %{
      method: "GET",
      path: "/api/admin/audit_log?trait_id=",
      purpose: "Read-only log of relationship, rule, sensitivity, and search-term changes"
    },
    %{
      method: "GET",
      path: "/api/admin/ad_categories?q=&category_id=&cohort=&active=",
      purpose: "Ad taxonomy rows grouped by category, with media piece counts"
    },
    %{
      method: "POST",
      path: "/api/admin/ad_categories/import",
      purpose: "Upsert taxonomy rows on row_id (dry_run supported)"
    },
    %{
      method: "POST",
      path: "/api/admin/ad_categories/remap",
      purpose: "Move media pieces from one row to another (dry_run supported)"
    },
    %{
      method: "POST",
      path: "/api/admin/ad_categories/prune",
      purpose: "Delete rows no media piece uses (dry_run supported)"
    },
    %{
      method: "GET",
      path: "/api/admin/media_piece_types",
      purpose: "Ad types with pricing, required fields, and whether the API can create them"
    },
    %{
      method: "GET",
      path: "/api/admin/media_pieces?marketer_id=&row_id=&active=&q=&api_ref_prefix=",
      purpose: "Ads, filtered by marketer, ad category row, and api_ref prefix"
    },
    %{
      method: "POST",
      path: "/api/admin/media_pieces",
      purpose: "Create an ad with an HTTPS image_url or multipart banner (dry_run supported)"
    },
    %{
      method: "PATCH",
      path: "/api/admin/media_pieces/:id",
      purpose: "Edit an ad (dry_run supported)"
    },
    %{
      method: "DELETE",
      path: "/api/admin/media_pieces/:id",
      purpose: "Delete an ad that no run or ad event uses (dry_run supported)"
    },
    %{
      method: "GET",
      path: "/api/admin/marketers?q=&domain=&api_ref_prefix=&has_ptp=",
      purpose: "Marketers with counts of campaigns, ads, targets, groups, sequences, members"
    },
    %{
      method: "POST",
      path: "/api/admin/marketers",
      purpose:
        "Find-or-create a marketer by api_ref (required); dry_run and on_existing supported"
    },
    %{
      method: "PATCH",
      path: "/api/admin/marketers/:id",
      purpose: "Edit a marketer (dry_run supported)"
    },
    %{
      method: "DELETE",
      path: "/api/admin/marketers/:id",
      purpose: "Delete a marketer with no dependents (dry_run supported)"
    },
    %{
      method: "POST",
      path: "/api/admin/trait_groups",
      purpose: "Create a trait group from existing traits (dry_run supported)"
    },
    %{
      method: "PATCH",
      path: "/api/admin/trait_groups/:id",
      purpose: "Rename a trait group (title and description only, dry_run supported)"
    },
    %{
      method: "POST",
      path: "/api/admin/zip_codes/lookup",
      purpose:
        "Resolve a list of zips to trait ids for one parent. One call, not one zip at a time"
    },
    %{
      method: "GET",
      path: "/api/admin/zip_codes?q=",
      purpose:
        "Search up to 50 STANDARD zip traits. A 5-digit q is exact. Do not call once per zip"
    },
    %{
      method: "POST",
      path: "/api/admin/targets/builds",
      purpose: "Build a target bullseye outward from existing trait groups"
    },
    %{
      method: "PATCH",
      path: "/api/admin/targets/:id",
      purpose:
        "Rename a target (title and description only). Allowed while frozen. dry_run supported"
    },
    %{
      method: "POST",
      path: "/api/admin/media_sequences",
      purpose: "Create a sequence and its one run, filling PTP frequency defaults"
    },
    %{
      method: "POST",
      path: "/api/admin/campaigns",
      purpose: "Create a draft campaign with bids. Launch is a separate confirm call"
    },
    %{
      method: "POST",
      path: "/api/admin/campaigns/:id/launch",
      purpose: "Launch a campaign. Requires confirm: true"
    },
    %{
      method: "POST",
      path: "/api/admin/ptp_campaigns/builds",
      purpose: "Create one PTP campaign end to end. Never launches"
    },
    %{
      method: "GET",
      path: "/api/admin/reports/ptp_coverage?month=YYYY-MM",
      purpose: "PTP delivery by user, campaign, band, and api_ref scope"
    },
    %{
      method: "GET",
      path: "/api/admin/qai_guides",
      purpose:
        "List Qai coaching playbook & reference guides (filter by search, audience, published, always_in_prompt)"
    },
    %{
      method: "GET",
      path: "/api/admin/qai_guides/prompt_preview",
      purpose: "Preview the exact coaching playbook & guide index injected into Qai's prompts"
    },
    %{
      method: "GET",
      path: "/api/admin/qai_guides/:id",
      purpose: "Inspect one Qai guide by numeric id or slug"
    },
    %{
      method: "POST",
      path: "/api/admin/qai_guides",
      purpose: "Create a Qai guide (supports dry_run: true)"
    },
    %{
      method: "PATCH",
      path: "/api/admin/qai_guides/:id",
      purpose: "Update a Qai guide by id or slug (supports dry_run: true)"
    },
    %{
      method: "DELETE",
      path: "/api/admin/qai_guides/:id",
      purpose: "Delete a Qai guide by id or slug (supports dry_run: true)"
    },
    %{
      method: "GET",
      path: "/api/admin/qai_guides/:id/revisions",
      purpose: "Inspect revision/audit history for a Qai guide by id or slug"
    },
    %{
      method: "POST",
      path: "/api/admin/qai_guides/sync",
      purpose:
        "Check QAI_PUBLIC_GUIDES_URL and digest updated public guide content into a draft for review"
    }
  ]

  def show(conn, params) do
    with {:ok, topics} <- topics(params["topic"]) do
      guide = topics |> Enum.map(&Map.fetch!(@guides, &1)) |> Enum.join("\n\n---\n\n")

      if params["format"] == "json" do
        json(conn, %{version: @version, topics: topics, guide: guide, endpoints: @endpoints})
      else
        conn
        |> put_resp_content_type("text/markdown")
        |> send_resp(200, guide)
      end
    else
      {:error, reason} -> Responder.error(conn, reason)
    end
  end

  defp topics(nil), do: {:ok, @topics}
  defp topics(""), do: {:ok, @topics}
  defp topics("all"), do: {:ok, @topics}
  defp topics(topic) when topic in @topics, do: {:ok, ["overview", topic] |> Enum.uniq()}
  defp topics(_), do: {:error, :unknown_topic}
end
