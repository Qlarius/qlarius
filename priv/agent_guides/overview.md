# Qadabra admin API: guide for AI agents

You are calling the Qadabra admin API on behalf of a Qadabra admin. Read this
guide before making any write. It is served at `GET /api/admin/agent_guide`
(`?format=json` for JSON, `?topic=creators`, `?topic=content_groups`,
`?topic=traits`, `?topic=ad_categories`, `?topic=campaigns`,
`?topic=promo_sequences`, or `?topic=qai_guides` for one section).

## Authentication

- Send the admin API token on every request:
  `Authorization: Bearer <token>`.
- Never print, log, or repeat the token back to the user.
- `401 unauthorized` means the token is missing or wrong. `403 forbidden`
  means the token belongs to a user who is not an admin. Ask the admin for a
  valid token; do not retry in a loop.
- Writes are rate limited per admin. Send one pack at a time.

## How to work

1. Discover before you write. List what exists (`GET` endpoints) and pick
   the target by id. Never guess ids. Ids in this guide's example requests are
   placeholders unless the text says otherwise, so always read the real ones
   from the system you are calling.
2. Use `dry_run: true` first on every write that supports it. Show the admin
   the result (counts, titles, warnings) and wait for a yes before sending the
   same body without `dry_run`.
3. Prefer structured sources over scraping. A feed or official API is more
   reliable than a web page.
4. Report results plainly: what was created, updated, unchanged, or skipped,
   and every warning.
5. Campaign-building creates (marketers and the records under them) require
   an `api_ref` key you build from the inputs. Read `?topic=campaigns`,
   section "API reference keys", before your first create.

## Errors

Every error body has `error` (a code), `message`, and `guide` (this page).

- `422 invalid_pack`: `errors` lists `{index, message}` per piece or
  `{field, message}` for the group. Fix those entries and resend.
- `422 invalid`: a validation failure with per-field `errors`.
- `404 not_found`: the id does not exist. Re-run discovery.
- `422 request_failed`: a remote fetch failed (for example a feed returned
  403 or is not RSS). The `message` says why.
- Other `422` codes name the problem directly (for example
  `catalog_not_found`, `content_group_not_in_catalog`, `feed_url_required`).

## Endpoints

| Method | Path | Purpose |
| --- | --- | --- |
| GET | /api/admin/agent_guide | This guide |
| GET | /api/admin/creators | Creators and their catalogs |
| GET | /api/admin/content_groups?catalog_id= | Groups in a catalog, including display toggles and absolute `image_url` |
| POST | /api/admin/tiqit_classes/bulk | Set or remove tiqit prices in one transaction (see `?topic=content_groups`) |
| PATCH | /api/admin/content_groups/:id | Update a group. `image_url` sets the image; `show_piece_thumbnails` turns episode images on (see `?topic=content_groups`) |
| GET | /api/admin/rss/preview?feed_url= | Read a podcast feed |
| POST | /api/admin/content_groups/rss_imports | Import a feed as a group |
| POST | /api/admin/content_groups/packs | Create or update a group from a pack |
| POST | /api/admin/content_groups/:id/sync | Add new episodes from a group's feed; `{"reorder": true}` also puts the group in episode order |
| POST | /api/admin/traits/design_packs | Create or reform a parent trait |
| PATCH | /api/admin/traits/:id | Update a trait, including parent `sensitivity_score` (0 Everyday, 1 Personal, 2 Very personal; see `?topic=traits`) |
| GET | /api/admin/traits?missing_builder_headline=true | Parents whose Builder card has no conversational headline (see `?topic=traits`, section "Builder cards") |
| PATCH | /api/admin/traits/bulk_rules | Card text, sensitivity levels, and count and freshness rules on many parents at once |
| PUT | /api/admin/trait_categories/:id/artwork/:theme | Add or replace a trait category's card image |
| POST | /api/admin/trait_relationships | `conflicts`, `requires`, and directed `excludes` rows; list with `?trait_id=&kind=&direction=from|to` (see `?topic=traits`) |
| GET | /api/admin/traits/integrity_report | Read-only catalog checks, including an `excludes` health section |
| GET | /api/admin/ad_categories | Sponster ad taxonomy rows by category; also import, remap, prune (see `?topic=ad_categories`) |
| GET | /api/admin/marketers | Marketers with counts; also create (find-or-create by `api_ref`), update, delete (see `?topic=campaigns`) |
| GET | /api/admin/promo_sequences | Embed banner sequences (wide and narrow tracks, bounce image). Assign with `promo_sequence_id` on a recipient (see `?topic=promo_sequences`) |
| GET | /api/admin/media_piece_types | Ad types, pricing, required fields, and which types the API can create |
| POST | /api/admin/media_pieces | Create an ad (HTTPS image or multipart banner); also list, update, delete |
| POST | /api/admin/trait_groups | Trait groups (`role` include or anti, single or multi-topic), then targets, sequences, campaigns, a one-call PTP build, and the coverage report (see `?topic=campaigns`) |
| PATCH | /api/admin/trait_groups/:id | Rename a trait group. `title` and `description` only |
| PATCH | /api/admin/targets/:id | Rename a target. `title` and `description` only, including when the target is frozen |
| GET | /api/admin/targets/:id/suggestions | Answers a marketer may want to keep out, from catalog `excludes` rows; dismiss or reopen per topic, attach with `POST /targets/:id/anti_groups` |
| GET | /api/admin/qai_guides | Qai coaching playbook & reference guides (`GET/POST/PATCH/DELETE`, `prompt_preview`, and `sync` from `QAI_PUBLIC_GUIDES_URL`; see `?topic=qai_guides`) |

Full schemas: `docs/admin_content_group_api.openapi.yaml`,
`docs/admin_tiqit_class_api.openapi.yaml`,
`docs/admin_trait_survey_api.openapi.yaml`,
`docs/admin_ad_category_api.openapi.yaml`, and
`docs/admin_campaign_api.openapi.yaml` in the Qadabra repository.
