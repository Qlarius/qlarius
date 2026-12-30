# Qai Sendblue Multi-Line Requirements

Status: **DRAFT. Docs only. Implementation has not started.**
Owner: Trae
Last updated: 2026-12-26

This plan prepares Qai's Sendblue messaging layer for more than one dedicated line. It is written so a founder can follow the intent and so an Elixir/Phoenix coding agent can implement it directly. Paths, module names, and conventions below were checked against `main`.

Companion prompt for the coding agent: `docs/qai_sendblue_multi_line_cursor_prompt.md`.

## 1. Goal and Context

Prepare Qai's Sendblue messaging layer for multi-line scaling before the Phoenix launch so Qadabra does not hit Sendblue's 1,000 inbound contacts/day per-line limit.

Sendblue's AI Agents plan is inbound-first. Each dedicated line can take up to 1,000 unique inbound contacts in a rolling 24-hour window. Replies inside that window are unlimited. After the window expires, follow-up outreach is capped at 200 contacts/day/line. The plan supports adding dedicated lines from the Sendblue dashboard or through the Line Provisioning API at $100/line/month. The account also has an account-wide "Automatic API line selection" setting.

Today Qadabra has one line, stored as `QAI_PHONE_NUMBER`. This refactor prepares:

- the data model
- inbound and outbound routing
- the contact card
- the UI
- provisioning readiness

so each connected MeFile is pinned to its assigned Sendblue line. Production behavior stays the same until Trae flips the feature flag/config.

The Phoenix launch will bring a burst of first-time inbound texts. One line at 1,000 inbound contacts/day is the hard ceiling. Adding lines later is cheap compared with rewriting routing under launch traffic. The safe path is to land the pin, backfill, and routing now, keep the gate off, then add line 2 when Trae is ready.

## 2. Current State on `main`

Checked against the current `main` tree.

### 2.1 Connection schema

`qai_messaging_connections` is mapped by `Qlarius.Qai.Messaging.Connection` in `lib/qlarius/qai/messaging/connection.ex`.

- The row belongs to `me_file_id`.
- `priv/repo/migrations/20261201120000_add_qai_messaging.exs` creates a unique index on `[:me_file_id]` and an index on `[:status, :backoff_until]`.
- `priv/repo/migrations/20261202120000_add_onboarding_state_to_qai_messaging_connections.exs` later added `onboarding_state`.
- `Qlarius.YouData.MeFiles.MeFile` in `lib/qlarius/youdata/mefiles/me_file.ex` has `has_one :qai_messaging_connection`.
- There is no line column today.

Connection lifecycle lives on `Qlarius.Qai.Messaging` in `lib/qlarius/qai/messaging.ex` (`upsert_connection/2`, `update_connection/2`, `get_connection_by_me_file/1`).

### 2.2 Default phone number

The env var `QAI_PHONE_NUMBER` is read only in `config/runtime.exs`. That block runs when `config_env() != :test`. The trimmed value is stored as `:qlarius, :qai_messaging, :phone_number`.

- Blank in prod becomes `nil`.
- Blank in dev becomes `"+15550100724"`.
- `config/dev.exs` and `config/test.exs` also set `:phone_number` to `"+15550100724"` for those environments.

`Qlarius.Qai.Messaging.phone_number/0` reads that config key. `formatted_phone_number/1`, `sms_uri/2`, `qr_svg/1`, and `vcard_url/0` all start from the single default number. `vcard_url/0` returns `{scheme}://{host}/qai/contact.vcf` with no line query.

### 2.3 Sendblue adapter already accepts `from_number`

`Qlarius.Qai.Messaging.Adapters.Sendblue` in `lib/qlarius/qai/messaging/adapters/sendblue.ex` already does:

`Keyword.get(opts, :from_number) || config(:phone_number)`

in `send_message/3`, `send_contact_card/3`, and `send_typing_indicator/2`.

`Qlarius.Qai.Messaging.Adapters.Local` in `lib/qlarius/qai/messaging/adapters/local.ex` already records `from_number` on `send_message/3` and `send_contact_card/3`. `send_typing_indicator/2` currently ignores opts and returns `:ok`.

### 2.4 Inbound parse and webhook enqueue

`Sendblue.parse_inbound/1` reads `to_number`. It does not read `sendblue_number`. Sendblue inbound webhooks include both fields. On inbound, `sendblue_number` is the Sendblue line that received the text, and `to_number` is the recipient (the same line in the usual case).

`QlariusWeb.Webhooks.QaiMessagingController` in `lib/qlarius_web/controllers/webhooks/qai_messaging_controller.ex` handles `POST /webhooks/qai/:provider`. After parse, it currently drops `to_number` before enqueuing Oban jobs for `Qlarius.Jobs.ProcessQaiInboundMessageWorker`.

Registered senders: the controller stores the inbound body on `qai_messages` (`Qlarius.Qai.Message`, metadata map) and enqueues only `message_id`, `external_id`, and `provider`. Raw phone numbers and message bodies stay out of `oban_jobs.args`.

Unregistered senders: the controller enqueues `encrypted_from` using `ProcessQaiInboundMessageWorker.encrypt_phone/1`, which is `Phoenix.Token.encrypt/3` with salt `"qai-inbound-phone-v1"`. There is no line token today.

The controller normalizes the sender with `Qlarius.Auth.normalize_phone/1` in `lib/qlarius/auth.ex` (E.164 via `ExPhoneNumber`).

### 2.5 Outbound callers do not pass `:from_number`

These callers send through `Messaging.send_message/3`, `Messaging.send_outbound_messages/3`, `Messaging.send_contact_card/2`, or `Messaging.send_typing_indicator/2` with no `:from_number`:

- `Qlarius.Jobs.ProcessQaiInboundMessageWorker` (`lib/qlarius/jobs/process_qai_inbound_message_worker.ex`): command replies, unregistered invite, handshake welcome, contact card, kickoff, typing indicator, conversation replies
- `Qlarius.Jobs.SendQaiCheckInWorker` (`lib/qlarius/jobs/send_qai_check_in_worker.ex`)
- `Qlarius.Jobs.SendHourlyQaiAdAlertsWorker` (`lib/qlarius/jobs/send_hourly_qai_ad_alerts_worker.ex`)
- `Qlarius.Jobs.AdvanceQaiOnboardingWorker` (`lib/qlarius/jobs/advance_qai_onboarding_worker.ex`)
- `QlariusWeb.QaiLive` (`lib/qlarius_web/live/qai_live.ex`), in `maybe_mirror_to_messages/2`

Until callers pass `from_number`, every outbound send uses the adapter fallback, which is the single default line.

### 2.6 Contact card endpoint

`GET /qai/contact.vcf` is routed in `lib/qlarius_web/router.ex` (`scope "/qai"`) to `QlariusWeb.QaiVCardController` (`lib/qlarius_web/controllers/qai_vcard_controller.ex`). The controller calls `Qlarius.Qai.Messaging.VCard.generate/1` with no opts, so the vCard TEL line is only the single default number. `VCard.generate/1` already accepts `phone_number:` and otherwise falls back to `Messaging.phone_number()`. Handshake sends the card through `Messaging.send_contact_card/2`, which uses `Messaging.vcard_url/0`.

### 2.7 UI surfaces

These surfaces read the single default number:

- `QlariusWeb.Components.QaiConnectCard` (`lib/qlarius_web/components/qai_connect_card.ex`) reads `Messaging.phone_number/0`, `Messaging.formatted_phone_number/1`, `Messaging.sms_uri/2`, and `Messaging.qr_svg/1`.
- `lib/qlarius_web/components/auth_steps.ex` embeds `qai_connect_card` and also assigns `Messaging.sms_uri(:apple)` and `Messaging.sms_uri(:android)` on the signup welcome panel.
- `lib/qlarius_web/live/user_settings_live.ex` shows `Qai's number: {Messaging.formatted_phone_number()}` on the Qai Messaging settings panel.
- `QlariusWeb.Dev.QaiMessagesSimulatorLive` (`lib/qlarius_web/live/dev/qai_messages_simulator_live.ex`) uses `Messaging.phone_number/0` as inbound `to_number` and shows `Messaging.formatted_phone_number/0`. The simulator route is `live "/qai_messages"` under the dev scope. The contact card link on that page is `/qai/contact.vcf`.

Connect card hosts: `/text/qai` (`QlariusWeb.QaiConnectLive`), Home (`QlariusWeb.HomeLive`), and the AuthSheet welcome step.

### 2.8 Proxy phone routing today

`Messaging.resolve_active_target_for_phone/1` maps an inbound E.164 number to the true user, the active persona (proxy or self), and that persona's MeFile. Proactive workers send to `true_user.mobile_number_encrypted` and append a `[Proxy: @alias]` footer when the active persona is a proxy. Each MeFile can have its own `qai_messaging_connections` row. Nothing today keeps those rows on the same Sendblue line.

### 2.9 Existing tests to extend

- `test/qlarius/qai/messaging_test.exs`
- `test/qlarius/qai/onboarding_test.exs`
- `test/qlarius_web/controllers/webhooks/qai_messaging_controller_test.exs` (includes `GET /qai/contact.vcf`)
- `test/qlarius_web/live/qai_messaging_live_test.exs`
- `test/qlarius_web/live/qai_live_test.exs`

## 3. Data Model and Backfill Migration

Add nullable `sendblue_line` to `qai_messaging_connections`.

- Migration column type: `:text` (repo convention for text columns).
- Schema field on `Qlarius.Qai.Messaging.Connection`: `:string`, matching `provider` and `status`.
- Cast `sendblue_line` in `Connection.changeset/2`.
- Add a non-unique index on `[:sendblue_line]` for per-line counts and capacity checks.
- Follow existing migration naming (`priv/repo/migrations/YYYYMMDDHHMMSS_*.exs`). Latest migrations on `main` are dated 2026-12-25, so the new timestamp must be later than those files.
- Prefer the Ecto DSL. A data backfill may use `execute/2` with a reverse, per `.cursor/rules/ecto.mdc`. The backfill SQL must not call schema modules that can drift.

### 3.1 Mandatory backfill for existing connections

The migration MUST backfill every existing row in `qai_messaging_connections` with the current `QAI_PHONE_NUMBER`.

Steps:

1. Read `QAI_PHONE_NUMBER` from the environment.
2. Trim it.
3. Normalize to E.164 with the same rule as `Qlarius.Auth.normalize_phone/1`.
4. Accept the value only when it matches `^\+[0-9]{8,15}$`.
5. Stamp that E.164 value onto every existing `qai_messaging_connections.sendblue_line`.

Environment rules:

- Outside prod (dev/test), if `QAI_PHONE_NUMBER` is blank, fall back to `"+15550100724"`.
- In prod, if `QAI_PHONE_NUMBER` is blank, log a warning and leave rows `NULL` so the migration never breaks a deploy. Runtime fallback still covers `NULL`.
- If the env value is present but fails E.164 validation after trim and normalize, treat it like a blank value for that environment (dev/test fallback, prod warning and leave `NULL`).

Scope of the backfill:

- Update existing rows in `qai_messaging_connections` only.
- Do NOT create connection rows for MeFiles that have never connected.

Keep `sendblue_line` nullable. When the value is `nil`, runtime still falls back to `Messaging.phone_number()`.

### 3.2 Deploy ordering

When this later ships, run the migration before the new app code serves traffic. The column and backfill must exist before any code reads `sendblue_line`. This docs PR does not deploy.

## 4. Refactoring `QAI_PHONE_NUMBER` Out of the Sendblue / iMessage Layer

Keep `QAI_PHONE_NUMBER` as the default/fallback line. `Messaging.phone_number/0` stays the public reader for that default.

Add helpers on `Qlarius.Qai.Messaging`:

- `normalize_line/1`: trim and convert to E.164 through `Qlarius.Auth.normalize_phone/1`. Return `nil` for blank or invalid input after the `^\+[0-9]{8,15}$` check.
- `line_for_connection/1`: return the connection's `sendblue_line` when present, otherwise `Messaging.phone_number()`.
- `line_for_me_file/1`: load the MeFile's connection and apply `line_for_connection/1`. If there is no connection, return the default/new-user line (see Open Decisions).
- `line_opts/1`: return `[from_number: line]` for adapter calls. Accept a connection, a MeFile id, or an already resolved E.164 line.

While the multi-line routing gate is OFF, helpers may still resolve a line, and outbound sends must keep today's behavior: the default `Messaging.phone_number()`. After the gate is ON, every outbound send uses the pinned line, with fallback to the default when `sendblue_line` is `NULL`.

### 4.1 Explicit `from_number` on every outbound caller

Pass explicit `from_number` from:

- inbound worker replies, commands (STOP, START, PAUSE, FORGET, SIGNIN, soft-stop), handshake welcome, kickoff, contact card, and typing indicator
- unregistered invite replies
- proactive workers: `SendQaiCheckInWorker`, `SendHourlyQaiAdAlertsWorker`, `AdvanceQaiOnboardingWorker`
- `QlariusWeb.QaiLive` mirroring in `maybe_mirror_to_messages/2`

`Messaging.send_message/3`, `send_outbound_messages/3`, `send_contact_card/2`, and `send_typing_indicator/2` should receive those opts from the caller. The Sendblue adapter fallback to `config(:phone_number)` stays as a last safety net.

### 4.2 Local adapter typing indicator

Update `Qlarius.Qai.Messaging.Adapters.Local.send_typing_indicator/2` so tests can see the `from_number` that would have been used. Record it the same way Local already records `from_number` on outbound texts and contact cards (ETS + PubSub, and the test pid message if present).

### 4.3 Line-aware contact cards

Make contact cards line-specific.

- Build a vCard URL such as `/qai/contact.vcf?line=<E.164>`.
- URL-encode the `+` in the query value.
- `QlariusWeb.QaiVCardController` validates `line` against known lines: the default line, or any line stored on a connection.
- Unknown or invalid `line` values fall back to the default card, or return 404. Pick one behavior and keep it consistent. Prefer serving the default card for a missing `line` so today's `/qai/contact.vcf` URL keeps working.
- Generate with `VCard.generate(phone_number: line)`.
- Handshake `Messaging.send_contact_card/2` must pass both the line-specific `vcard_url` and `from_number`.
- Keep `Messaging.vcard_url/0` as the default URL with no query so current links still work.

### 4.4 UI

Update UI so a connected MeFile sees its assigned line, and an unconnected visitor sees the default/new-user line:

- `QaiConnectCard` (number, Open Messages SMS URI, copy number, QR code)
- `auth_steps.ex` SMS URIs and the embedded connect card
- `user_settings_live.ex` "Qai's number"
- `/text/qai`, Home connect panel, AuthSheet welcome
- dev simulator number, inbound `to_number`, and contact card link

`Messaging.sms_uri/2` and `Messaging.qr_svg/1` need to accept the chosen line. Keep the current default-number behavior when no line is passed, so the gate-off path stays unchanged.

## 5. Inbound-First Flow Adaptation and Thread Consistency Guarantees

Qai is inbound-first. The user texts a Qai line, then Qai replies on that same thread.

### 5.1 Parse the receiving line

Update `Sendblue.parse_inbound/1` to read `sendblue_number` first, then fall back to `to_number`. Normalize the chosen value to E.164 with `Messaging.normalize_line/1`. Keep returning the value on the inbound map (today's `to_number` field is the right place, or add a clearly named line field and have the controller read it). Local adapter parse can keep using `to_number` or the configured phone.

Also update `fallback_external_id/4` so a payload that only has `sendblue_number` still fingerprints stably.

### 5.2 Registered senders

Store `"sendblue_line"` in `qai_messages.metadata` when the controller persists the inbound user message. Never put raw phone numbers in `oban_jobs.args`. The worker already loads the message by `message_id` and can read the line from metadata.

### 5.3 Unregistered senders

Pass an encrypted line token alongside `encrypted_from`, using the same `Phoenix.Token` pattern (`ProcessQaiInboundMessageWorker.encrypt_phone/1` / `decrypt_phone/1`, salt `"qai-inbound-phone-v1"`, or a sibling encrypt helper with the same salt family). The invite reply must go out from the exact line the sender texted. Keep raw line numbers out of `oban_jobs.args`.

If the line is missing, fall back to the default line.

### 5.4 Pinning on handshake, START, and connection creation

When a connection is created or completed:

- Stamp `sendblue_line` from the inbound line.
- If the inbound line is missing, stamp the default `Messaging.phone_number()` when that default is a valid E.164 value.
- If an existing connection has `sendblue_line` `NULL`, fill it in from the inbound line or the default.

Apply this on first handshake (`handle_first_handshake`), START when a connection is created, and any other path that inserts a `qai_messaging_connections` row.

Stamping the column can happen even while the routing gate is OFF, so existing and new connections are ready when Trae flips the gate. Outbound routing still stays on the default line until the gate is ON.

### 5.5 Thread consistency

- Always pass explicit `from_number` on every outbound Sendblue call once the routing gate is ON.
- If a user with a pinned line texts a different Qai line, keep their pinned line. Do not silently re-pin. Log the mismatch (me_file_id, pinned line, inbound line; no extra PII beyond what logs already allow). The reply-line choice is listed in Open Decisions. Until Trae decides, keep the pin and log.
- Proxy users: connections that share the same true user's phone number must share the same `sendblue_line`, so one phone thread stays on one Sendblue number. When pinning a proxy MeFile, copy the true user's (admin) pinned line if that connection already has one. When pinning the admin MeFile, copy that line onto proxy connections that share the phone. Recommended default: yes, they share. Confirm in Open Decisions.

Proactive workers send to the true user's phone. They must use the shared pinned line for that phone thread.

## 6. Sendblue Automatic Line Selection and Line Provisioning API Integration

### 6.1 Automatic API line selection

Sendblue's account-wide setting is named "Automatic API line selection". An admin turns it on under Settings -> API keys -> Sending behavior in the Beta Dashboard, or Settings -> API Settings -> Sending behavior in the legacy dashboard. Both dashboards control the same setting. It is off by default.

When the setting is on and a send omits `from_number`, Sendblue may pick another eligible line. Explicit `from_number` remains authoritative.

Recommendation: keep Automatic API line selection **OFF**. Qai must own thread consistency. If Sendblue silently rotates an existing conversation onto another line, the user sees a new number, the pin in our database is wrong, and the new line can count the person as a new inbound contact.

Qai should keep sending explicit `from_number` even if that dashboard setting is later turned on.

### 6.2 Line Provisioning API readiness

Credential-based line management is available for eligible Sendblue AI Agents / `inbound_only` accounts. Base URL is `https://api.sendblue.com`. Auth uses the same `sb-api-key-id` and `sb-api-secret-key` headers as the current Sendblue adapter.

Useful endpoints:

- List account lines: `GET /api/lines`
- Check provisioning limits: `GET /accounts/limits` (defaults: 3 lines/day and 10 lines/30 days for provision and for deprovision)
- Optional capacity read for later: `GET /api/v2/lines/usage` (new-contact usage and remaining capacity per line)
- Add line ($100/line/month): two-step `POST /accounts/lines/provision-preview` then `POST /accounts/lines/provision-confirm`. The preview token is single-use and valid for 10 minutes. Confirm returns `phone_number` and `worker_id`.
- Remove line: `POST /accounts/lines/deprovision-preview` then `POST /accounts/lines/deprovision-confirm`. Deprovision preview takes `phone_number` in E.164. API deprovisioning requires automatic line provisioning on the Sendblue account. The released number cannot be recovered.
- Older `POST /accounts/lines/add-line` (and `GET /accounts/lines/line-request/:lineRequestTicketId`) is deprecated. Do not build on it.

Design a clean, config-gated client/module boundary for Line Provisioning so it is ready to wire up when Trae enables it. Suggested home: a module under `Qlarius.Qai.Messaging`, for example `Qlarius.Qai.Messaging.LineProvisioning`, using Req the same way `Adapters.Sendblue` does.

Requirements for that boundary:

- Gate every live HTTP call behind the provisioning flag/config. Default OFF.
- With the gate OFF, functions return a clear `{:error, :provisioning_disabled}` (or equivalent) and make no network call.
- Do not make any live provisioning calls in this work.
- Do not purchase a line.
- Keep Sendblue API secrets on the existing `:qai_messaging` config (`sendblue_api_key_id`, `sendblue_api_secret`).
- Tests stub HTTP with Req.Test, matching the current Sendblue adapter tests.

This work prepares the client. Trae buys or provisions lines later, from the dashboard or by enabling the gate.

## 7. Feature Flag and Config Gating

Follow the codebase's existing runtime gating pattern: `global_variables` read via `Qlarius.System.get_global_variable/2`, as in `Qlarius.YouData.TagRecommendations.Rollout`, combined with `:qai_messaging` config.

Suggested names (implementation may adjust if a clearer name fits the same pattern):

- Global variable `QAI_MULTI_LINE_ROUTING`: value `"on"` enables per-MeFile line routing. Missing or any other value means OFF.
- Global variable `QAI_LINE_PROVISIONING`: value `"on"` enables live Line Provisioning API calls. Missing or any other value means OFF.
- Matching `:qai_messaging` config keys so tests and local runs can override without a deploy. Global variable `"on"` is the production switch. Config can force the gate on in test.

Default both gates to OFF.

Required behavior with the routing gate OFF:

- Production send, receive, contact card, and UI stay 100% unchanged.
- Schema column and backfill still stamp existing connections with `QAI_PHONE_NUMBER`.
- New connections may still store `sendblue_line` for later use.
- Outbound `from_number` stays the default line.

Required behavior with the routing gate ON:

- Pin and route per the rules in sections 4 and 5.
- `NULL` `sendblue_line` still falls back to `Messaging.phone_number()`.

A small rollout helper next to Messaging is appropriate, in the same style as `Qlarius.YouData.TagRecommendations.Rollout`. Admin can flip global variables at `/admin/global_variables`.

## 8. Explicit Non-Goals

- No production deploy to Gigalixir.
- No live Sendblue line purchases or provisioning API calls ($100/line/month).
- No touching production data.
- No automatic merging or pushing to `main`.
- No change to Sendblue's dashboard "Automatic API line selection" setting from this work. Leave it OFF.
- No creation of connection rows for MeFiles that have never connected.
- No requirement to turn the routing gate ON as part of landing the code.

## 9. Open Decisions for Trae

1. **Cross-line text behavior.** If a user with a pinned line texts a different Qai line, should Qai reply on the pinned line, reply on the line they just texted, or re-pin to the new line? Working default until decided: keep the pin, log the mismatch, and reply on the pinned line so the existing thread stays intact.
2. **New-user line selection once line 2 is added.** Should the app assign a line for the connect card, SMS URI, and QR before the user texts, or should everyone start on the default line and pin on first inbound? Working default until decided: everyone starts on the default line. Pin on first inbound handshake.
3. **Proxy MeFiles share the admin's pinned line.** Recommended: yes. One true-user phone should see one Qai number.

## 10. Verification and Test Plan

Add or extend tests for the outcomes below. Existing homes: `test/qlarius/qai/messaging_test.exs`, `test/qlarius_web/controllers/webhooks/qai_messaging_controller_test.exs`, `test/qlarius_web/live/qai_messaging_live_test.exs`, `test/qlarius_web/live/qai_live_test.exs`, and worker coverage already exercised from `messaging_test.exs`.

1. **Migration backfill.** Existing `qai_messaging_connections` rows receive the normalized `QAI_PHONE_NUMBER`. Dev/test blank env falls back to `"+15550100724"`. Invalid values do not stamp a non-E.164 string. MeFiles with no connection row stay without a connection row.
2. **Fallback on NULL.** `line_for_connection/1` and outbound sends use `Messaging.phone_number()` when `sendblue_line` is `NULL`.
3. **Inbound pinning from `sendblue_number` / `to_number`.** Parse prefers `sendblue_number`, falls back to `to_number`, normalizes to E.164. Handshake and START stamp `sendblue_line`. A `NULL` pin on an existing connection is filled in.
4. **Registered metadata.** Inbound registered messages store `"sendblue_line"` on `qai_messages.metadata`. Oban args still omit raw phone numbers.
5. **Unregistered encrypted line token.** Unregistered jobs carry an encrypted line token next to `encrypted_from`. The invite reply uses that line as `from_number`. Raw line numbers stay out of Oban args.
6. **Outbound pinning.** Replies, command replies, contact cards, typing indicators, check-in, hourly ad alerts, onboarding advance, and `QaiLive` mirroring pass the pinned `from_number` when the gate is ON.
7. **Local typing indicator.** Local adapter records `from_number` for typing indicators.
8. **Line-aware vCard endpoint.** `/qai/contact.vcf` still serves the default card. `/qai/contact.vcf?line=<known E.164>` serves that line. Unknown lines do not leak an arbitrary TEL value. Handshake contact card URL includes the pinned line when the gate is ON.
9. **UI line display.** Connected MeFile sees the assigned line on settings and related surfaces. Unconnected connect card, SMS URI, and QR use the default/new-user line. Gate OFF keeps today's single default number everywhere.
10. **Proxy line sharing.** Admin and proxy connections that share the true user's phone share `sendblue_line`. Proactive sends to that phone use the shared line.
11. **Cross-line inbound.** A pinned user texting a different known line does not silently re-pin. The mismatch is logged.
12. **Feature flag OFF vs ON.** Gate OFF: current single-line behavior. Gate ON: pinned routing. Provisioning gate OFF: Line Provisioning client makes no HTTP call.
13. **Sendblue adapter.** Existing `from_number` override tests still pass. Parse tests cover `sendblue_number`.

Manual checks after implementation (local): connect card on `/text/qai`, settings Qai panel, simulator inbound, and handshake contact card. Confirm the gate-off path still shows and sends from the single default number.
