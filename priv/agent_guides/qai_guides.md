# Qai guides

Qai (both in-app Web Qai and Qai Messages over SMS/iMessage) uses `qai_guides`
as its live coaching playbook and reference knowledge base. Changes saved
through this API take effect on Qai's very next turn with no deploy.

Every guide has:

- `slug` — unique lowercase hyphenated identifier (auto-generated from `title`
  if omitted on create).
- `title` — human-readable title.
- `summary` — one-sentence description shown in Qai's compact topic index.
- `body_markdown` — authoritative Markdown content.
- `audience` — `"public"` (consumer-shareable topics; linked to external public
  docs when `QAI_PUBLIC_GUIDES_URL` is configured) or `"qai_only"` (internal
  coaching rules never linked publicly).
- `always_in_prompt` — when `true` and `published: true`, the full
  `body_markdown` is injected into Qai's system prompt on every single turn
  under `QAI COACHING PLAYBOOK`. Keep `always_in_prompt` guides short and
  focused (like `coaching-rules`). Put longer reference docs on demand
  (`always_in_prompt: false`) so Qai fetches them via `get_qadabra_guide`.
- `published` — `true` makes the guide active for Qai; `false` keeps it as a
  draft.
- `display_order` — integer sort order (lower appears first).

All `:id` routes accept either the numeric `id` **or** the `slug` (for example
`GET /api/admin/qai_guides/coaching-rules` or
`PATCH /api/admin/qai_guides/mefile-best-practices`).

## Coaching standards

When reviewing or updating Qai's guides, reinforce Qadabra's core messaging:

- Never say "more tags = more ads" or encourage stuffing, guessing, or gaming
  tags to chase offers.
- Coach that **more, accurate, honest, specific, deep, and up-to-date tags**
  earn **better, more relevant, higher-value offers** — optimizing both
  usefulness and revenue.
- Explain clearly that padding or over-tagging hurts MeFile data integrity and
  causes advertisers to pass over a profile.
- Never name specific advertisers or guarantee payouts or ad volume.

## Review and preview

- `GET /api/admin/qai_guides` — list all guides, plus the current
  `public_guides_url` resolved from Global Variable `QAI_PUBLIC_GUIDES_URL`.
  Optional filters: `search`, `audience` (`public` or `qai_only`), `published`
  (`true` or `false`), and `always_in_prompt` (`true` or `false`).
- `GET /api/admin/qai_guides/:id` — inspect one guide by `id` or `slug`.
- `GET /api/admin/qai_guides/:id/revisions` — inspect recent change history
  (action, actor, changed fields, snapshots) by `id` or `slug`.
- `GET /api/admin/qai_guides/prompt_preview` — inspect the exact
  `QAI COACHING PLAYBOOK` and `QADABRA GUIDES & REFERENCE` text currently
  injected into Qai's system prompts. Use this before and after edits to verify
  prompt size and wording.

## Create, update, and delete

All write endpoints support `dry_run: true` (validates and returns what would
change without writing to the database). Send fields either at the top level or
nested under `qai_guide`.

- `POST /api/admin/qai_guides` — create a guide. Required: `title`,
  `body_markdown`. Optional: `slug`, `summary`, `audience` (default `"public"`),
  `always_in_prompt` (default `false`), `published` (default `true`),
  `display_order` (default `100`).
- `PATCH /api/admin/qai_guides/:id` — update any subset of writable fields by
  `id` or `slug`.
- `DELETE /api/admin/qai_guides/:id` — delete a guide by `id` or `slug`. Avoid
  deleting `coaching-rules` unless explicitly instructed by the admin.

## External public guide sync

The consumer-facing public guide is hosted externally (for example on
`qadabra.co`) and pointed to by Global Variable `QAI_PUBLIC_GUIDES_URL`. When
unset, blank, 404, or unreachable, public URLs and sync are silently ignored.

- `POST /api/admin/qai_guides/sync` — trigger an immediate check of
  `QAI_PUBLIC_GUIDES_URL` (HTTPS only, public IPs only via `SafeFetch`). If the
  page content changed (checked via SHA-256 hash), Qlarius strips HTML
  boilerplate and digests it into `public-guide-digest` as an **unpublished
  draft** (`published: false`, `always_in_prompt: false`) for admin review.
  Pass `{"force": true}` to re-digest even when the content hash is unchanged.
