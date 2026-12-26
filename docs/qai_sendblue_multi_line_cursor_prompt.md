# Cursor prompt: Qai Sendblue multi-line implementation

Copy everything below this line into Cursor.

---

Implement Qai Sendblue multi-line readiness in this Qlarius Phoenix app. Read `docs/qai_sendblue_multi_line_requirements.md` for the full reference. This prompt is self-contained enough to start, and the requirements doc is the source of truth if anything here is shorter.

## Goal

Prepare Qai's Sendblue messaging layer for multi-line scaling before the Phoenix launch so Qadabra does not hit Sendblue's 1,000 inbound contacts/day per-line limit.

Today Qadabra has one line (`QAI_PHONE_NUMBER`). Land the data model, backfill, inbound/outbound routing, contact card, UI, and Line Provisioning readiness so each connected MeFile can be pinned to its assigned Sendblue line. Production behavior must stay 100% unchanged until Trae flips the feature flag/config.

Sendblue AI Agents lines cost $100/line/month. Do not buy or provision a line in this work.

## Current state and evidence (verify on this checkout before editing)

Confirm these facts in the repo. If any path or behavior differs, follow the code and note the difference.

- `qai_messaging_connections` is `Qlarius.Qai.Messaging.Connection` in `lib/qlarius/qai/messaging/connection.ex`. It belongs to `me_file_id`. `priv/repo/migrations/20261201120000_add_qai_messaging.exs` has a unique index on `[:me_file_id]` and an index on `[:status, :backoff_until]`. `Qlarius.YouData.MeFiles.MeFile` has `has_one :qai_messaging_connection`. There is no line column today.
- `QAI_PHONE_NUMBER` is read only in `config/runtime.exs` into `:qlarius, :qai_messaging, :phone_number` (fallback `"+15550100724"` in dev when blank, `nil` in prod when blank). `config/test.exs` and `config/dev.exs` also set `:phone_number` to `"+15550100724"`.
- `Qlarius.Qai.Messaging.phone_number/0`, `formatted_phone_number/1`, `sms_uri/2`, `qr_svg/1`, and `vcard_url/0` live in `lib/qlarius/qai/messaging.ex` and today assume one default number. `vcard_url/0` is `/qai/contact.vcf` with no line query.
- `Qlarius.Qai.Messaging.Adapters.Sendblue` already supports `Keyword.get(opts, :from_number) || config(:phone_number)` in `send_message/3`, `send_contact_card/3`, and `send_typing_indicator/2`.
- `Sendblue.parse_inbound/1` reads `to_number` and does not read `sendblue_number`.
- `QlariusWeb.Webhooks.QaiMessagingController` currently drops `to_number` before enqueuing `Qlarius.Jobs.ProcessQaiInboundMessageWorker`. Registered senders store the body on `qai_messages` and enqueue `message_id` only. Unregistered senders enqueue `encrypted_from` via `Phoenix.Token` (`ProcessQaiInboundMessageWorker.encrypt_phone/1`). Raw phone numbers must stay out of `oban_jobs.args`.
- Outbound callers do not pass `:from_number`: `ProcessQaiInboundMessageWorker`, `SendQaiCheckInWorker`, `SendHourlyQaiAdAlertsWorker`, `AdvanceQaiOnboardingWorker`, and `QlariusWeb.QaiLive` mirroring.
- `Qlarius.Qai.Messaging.Adapters.Local.send_typing_indicator/2` ignores opts. Local already records `from_number` on texts and contact cards.
- `GET /qai/contact.vcf` (`QlariusWeb.QaiVCardController` / `Qlarius.Qai.Messaging.VCard.generate/1`) serves only the single default number. `VCard.generate/1` already accepts `phone_number:`.
- UI surfaces read the default number: `QlariusWeb.Components.QaiConnectCard`, `lib/qlarius_web/components/auth_steps.ex` (SMS URIs plus the connect card), `lib/qlarius_web/live/user_settings_live.ex`, and `QlariusWeb.Dev.QaiMessagesSimulatorLive`.
- Inbound phone lookup is proxy-aware through `Messaging.resolve_active_target_for_phone/1`. Proactive workers send to `true_user.mobile_number_encrypted`. Admin and proxy MeFiles can each have a connection row.
- Runtime feature gates in this codebase use `global_variables` via `Qlarius.System.get_global_variable/2`, as in `Qlarius.YouData.TagRecommendations.Rollout`, often combined with app config.
- Phone normalization already exists as `Qlarius.Auth.normalize_phone/1` (E.164).

## What to check

- Re-read the files named above and the current migrations list under `priv/repo/migrations/`.
- Trace every Qai outbound send, including command replies, handshake, contact card, typing indicator, unregistered invite, proactive workers, and QaiLive mirroring.
- Trace inbound webhook parse and enqueue for registered and unregistered senders.
- Trace every UI surface that shows Qai's number, SMS URI, or QR code.
- Check how proxy users share the true user's phone thread.

## Required outcomes

Work out the exact implementation. Match existing Qlarius module names, Ecto conventions (`:text` in migrations, `:string` in schemas), and the current messaging context. Do not leave TODOs or placeholders.

### Data model and mandatory backfill

- Add nullable `sendblue_line` (`:text`) to `qai_messaging_connections`, plus a non-unique index on `[:sendblue_line]`.
- The migration MUST backfill every existing row in `qai_messaging_connections` with the current `QAI_PHONE_NUMBER`, trimmed and normalized to E.164, validated against `^\+[0-9]{8,15}$`, so every existing connected MeFile is stamped with the line they are already effectively on.
- Outside prod (dev/test), fall back to `"+15550100724"` if `QAI_PHONE_NUMBER` is blank.
- In prod, if `QAI_PHONE_NUMBER` is blank, log a warning and leave rows `NULL` so the migration never breaks a deploy. Runtime fallback still covers `NULL`.
- Backfill existing rows in `qai_messaging_connections` only. Do NOT create connection rows for MeFiles that have never connected.
- Keep `sendblue_line` nullable and retain runtime fallback to `Messaging.phone_number()` when `nil`.
- The migration must be safe to run before the new app code serves traffic.

### Helpers and outbound pinning

- Keep `QAI_PHONE_NUMBER` as the default/fallback line (`Messaging.phone_number/0`).
- Add helpers on `Qlarius.Qai.Messaging`: `normalize_line/1` (via `Auth.normalize_phone/1` E.164), `line_for_connection/1`, `line_for_me_file/1`, and `line_opts/1` (`[from_number: line]`).
- Pass explicit `from_number` from every outbound caller: inbound worker replies/commands/handshake/kickoff/contact card/typing indicator, unregistered invites, proactive workers (check-in, hourly ad alerts, onboarding advance), and `QaiLive` mirroring.
- Update `Adapters.Local.send_typing_indicator/2` to record `from_number` for testability.

### Contact cards and UI

- Make contact cards line-aware: line-specific vCard URL (for example `/qai/contact.vcf?line=<E.164>`) validated against known lines (the default line or any line stored on a connection), using `VCard.generate(phone_number: line)`. Keep `/qai/contact.vcf` working as the default card.
- Update UI (`QaiConnectCard`, `auth_steps.ex`, `user_settings_live.ex`, SMS URIs, QR code, connect hosts, and the dev simulator) to display the MeFile's assigned line when connected, and the default/new-user line when unconnected.

### Inbound-first flow and thread consistency

- `Sendblue.parse_inbound/1`: read `sendblue_number` first, falling back to `to_number`, normalized to E.164.
- Registered senders: store `"sendblue_line"` in `qai_messages.metadata`. Never put raw phone numbers in `oban_jobs.args`.
- Unregistered senders: pass an encrypted line token alongside `encrypted_from` (same `Phoenix.Token` pattern) so the invite reply goes out from the exact line the sender texted.
- Pinning on handshake / START / connection creation: stamp `sendblue_line` from the inbound line (or default if missing). Fill in `NULL` on an existing connection if encountered.
- Always pass explicit `from_number` on every outbound Sendblue call when multi-line routing is on.
- If a user with a pinned line texts a different Qai line, keep their pinned line (do not silently re-pin) and log the mismatch. Reply-line choice is still an open decision for Trae; until then keep the pin.
- Proxy users: connections sharing the same true user's phone number must share the same `sendblue_line` so one phone thread stays on one Sendblue number. Recommended default: proxy MeFiles share the admin's pinned line.

### Sendblue Automatic API line selection and Line Provisioning readiness

- Automatic API line selection is Sendblue's account-wide setting (Settings -> API keys / API Settings -> Sending behavior, off by default). Explicit `from_number` remains authoritative. Keep Automatic API line selection OFF so Sendblue never silently rotates an existing conversation onto another line.
- Add a clean, config-gated client/module boundary for Line Provisioning, ready to wire up when Trae enables it, without making any live provisioning calls now.
- Endpoints to support behind that gate: `GET /api/lines`, `GET /accounts/limits` (default 3/day, 10/30 days), two-step add `POST /accounts/lines/provision-preview` then `POST /accounts/lines/provision-confirm` (10-minute single-use `preview_token`; confirm returns `phone_number` and `worker_id`), two-step remove `POST /accounts/lines/deprovision-preview` then `POST /accounts/lines/deprovision-confirm`. Older `POST /accounts/lines/add-line` is deprecated.
- With the provisioning gate OFF, the client must make no live HTTP calls.

### Feature flag and config gating

- Follow the existing runtime gating pattern (`global_variables` via `Qlarius.System.get_global_variable/2`, as in `Qlarius.YouData.TagRecommendations.Rollout`) combined with `:qai_messaging` config.
- Default the multi-line routing gate and the provisioning gate to OFF so production behavior is 100% unchanged until Trae flips them.
- The schema column and backfill still stamp existing connections with `QAI_PHONE_NUMBER` even while the routing gate is OFF.
- With the routing gate OFF, sends, contact cards, and UI keep today's single default number.

### Tests to add

Cover at least: migration backfill, fallback on NULL, inbound pinning from `sendblue_number`/`to_number`, outbound pinning on replies/contact cards/typing indicators/proactive workers/`QaiLive`, unregistered encrypted line token, line-aware vCard endpoint, UI line display, proxy line sharing, cross-line inbound does not re-pin, feature flag OFF vs ON, and provisioning gate OFF makes no HTTP call.

## Explicit non-goals

- Do not deploy to Gigalixir.
- Do not make live Sendblue line purchases or provisioning API calls ($100/line/month).
- Do not touch production data.
- Do not turn Sendblue Automatic API line selection on.
- Do not create connection rows for MeFiles that have never connected.
- Do not turn the routing gate ON as part of this implementation. Leave it OFF.

## Open decisions (do not block on these)

Use the working defaults in `docs/qai_sendblue_multi_line_requirements.md` section 9 unless Trae has already decided:

- Cross-line text: keep the pinned line, log the mismatch, reply on the pinned line.
- New users: everyone starts on the default line until line 2 exists; pin on first inbound handshake.
- Proxy MeFiles share the admin's pinned line: yes.
