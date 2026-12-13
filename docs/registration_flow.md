# Registration

Public signup is the AuthSheet on `/connect`. `/login` and public `/register` redirect there. Admin proxy creation still uses `RegistrationLive` with `?mode=proxy`.

## What a new person does

Phone, code, a short intro, alias, sex, birthdate, a STANDARD home ZIP, the sensitivity notice, and both confirmations. Then Create account. `Accounts.register_new_user/3` creates the user, MeFile, wallet ledger at $0, tags, and an optional referral in one transaction. Minimum age comes from `QlariusWeb.BirthdateRules` (16). Home ZIP is required for a new account. It is not a later access check.

`MeFiles.is_initialized?/1` is sex, an age tag, and a birthdate. An initialized account without a ZIP still passes. A profile missing sex, age, or birthdate is sent back to `/connect`.

## After the account exists

The session is created by `POST /auth/finalize_session`. Direct Connect (`:task_first_routing` on) skips the welcome chooser and opens one destination only after that POST succeeds:

1. The saved task (`return_to` or the protected page that sent them to Connect).
2. A recognized `utm_brand`, for a new account: YouData → `/me_file`, Sponster → `/ads` when a matched ad is already available, Tiqit → `/tiqit/arqade`, Qlink → `/qlink/support`, Qai → `/text/qai`.
3. Otherwise a new account opens `/ads` when a matched ad is already available, then Essentials when that survey is still open, then Home. A returning account opens Home unless a task was saved. The flag does not wait for ad matching to finish.

The flag is off in the default config, so the Meet Qai / Essentials / Ads / Home chooser stays. Embeds and popups keep Continue. A popup then loads `/auth/popup_done`. A failed finalize returns to the code step. The account already exists, so the next successful code signs in.

`:task_first_followup` is a separate switch. When it is on, the next Home visit can offer one unfinished step or Finish setup with Qai, plus Later. Later pauses setup reminders through the person's local day, including a maintenance check-in that was already queued. It does not opt them out of Qai, block a reply they send, or stop an ad alert they opted into. Ad-alert hours are unchanged. `:task_first_cohort` stays `:off` in shipped config, so the holdout label is inert and the two feature switches alone decide behavior. For a local experiment, set cohort to `:internal`: the holdout bucket keeps today's experience while the cohort bucket can take the new path.

## Local switches

| Key | Default | Dev |
|---|---|---|
| `:task_first_routing` | false | true |
| `:task_first_followup` | false | true |
| `:task_first_cohort` | off | off |

Nothing here turns those on in production.
