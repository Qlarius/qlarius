# MeFile Builder: approved decisions (2026-12-21)

The [original proposal](MEFILE_BUILDER_PROPOSAL_2026-12-21.md) is kept unchanged
for review. Where it differs from this note, this note wins. The decisions come
from the [team feedback](../MeFile%20Builder%20mode%20plan%20feedback.md) and the
approved "Guided MeFile Builder" plan.

## Superseded parts of the proposal

These are history, not implementation guidance.

| Proposal | Decision |
|----------|----------|
| Copy such as "Tell us a little" and "helps us get to know you" | Tags are the consumer's own data. Never describe tagging as disclosing something to anyone. |
| "One topic at a time" and other survey or topic language | Use the tag metaphor: "Build your MeFile, one tag at a time." |
| "You've got new matches! 3 new sponsorships are available" right after a save | No offer counts, amounts or deltas next to an edit. See "Progress and payouts" below. |
| Options A, B and D as the main screen | Sets of three cards in a swipeable row (see "Sets of three" below). This replaced Option C, Spotlight plus a personalized mix, on 2026-12-23. Qai is an optional entrance. |

## Copy

- "Tag" is both the noun and the verb: "Add tag", "Edit tag", "Want to tag something else?"
- One card is one tag, however many values it holds. Use "tags" only for several cards or topics.
- Card questions are natural questions: "How do you usually get around?" Nothing
  sits under the question (2026-12-25). `builder_description` stays on file but
  is not shown.
- Saves are confirmed as ownership: "Nice! Tag saved to your MeFile."

## Sets of three

- Three cards sit in a row. One is centred and its neighbours peek in at the
  sides. People can swipe, tap a side card or tap a dot.
- A saved card turns green, shows its values, then the row springs to the next
  card without a tag. Touching the row during that pause cancels the move.
  Editing a tag that was already added does not move the row.
- One dot per card: green once tagged, primary until then. The current dot is
  wider.
- When all three are tagged, a fourth card offers "Load 3 more" or "Done for now".
- Skip is the same choice as in the Index (2026-12-25): it saves the skip answer,
  turns the card green as "Skipped", and moves on. It counts toward the set, the
  tag count and targeting. It replaced Not interested, and earlier ones became
  skips. A card whose topic has no skip answer shows no Skip.
- Later saves nothing and swaps the card in place. Shuffle swaps only the
  cards without a tag.
- A suggestion counts as shown when its card reaches the middle, not when it is
  dealt.
- A set takes one card per category, and repeats a category only to fill a place
  that would stay empty.

## Second chances for skips

A skip can be changed in the Index at any time. A high-value one may also come
back as a card once, wherever it was skipped. It stays on file unless changed. Rules live in `TagRecommendations.SecondChance`.

| Comes back | When | Label on the card |
|------------|------|-------------------|
| After 30 days | A tag added since then links to it (`requires`) | "Goes with your [name] tag" |
| After 180 days | Tags in 3 or more topics were added since then | "Another look?" |

- High-value means an Essentials tag, or one of the five unanswered tags that
  could match the most for this MeFile (`near_match`). The second needs
  `MEFILE_SCORING_MODE` = `on`; otherwise only Essentials come back.
- A high score never shortens a wait, including one from Later.
- Everyday tags only. A skip on any other tag stands.
- Skipping again is for good. So is telling Qai to stop, which saves no answer.
- Builder only, at most one per set, and never the first card.
- The label never mentions value or sponsors. It names only an Everyday tag.
- Links read one way: the new tag must be the one that `requires` the other.
- Saving a tag again counts as adding it, because a save rewrites its row.

The day and topic counts are starting points. If most returning tags are skipped
again, drop the 180-day rule and keep the linked one.

## Progress and payouts

An instant offer reward teaches people which answers pay. Builder and Qai
therefore never show qualifying values, demand counts, bids, amounts or the
offer change caused by an edit. New sponsorships are announced later and
separately from tagging, once they are verified as current. Access to Ads,
payouts, eligibility and throttling do not change.

## Qai

- Blank lines separate a confirmation from the next question; each choice is on
  its own line.
- Branded and image links go first and the dialogue goes last, with one "above"
  cue, so chat lists preview the dialogue rather than a URL.
- Dictation uses the phone's own keyboard. There is no audio capture.

## Ranking performance

Scoring runs in one process per MeFile. Splitting it into supervised batches
was faster for a single request but slower once people arrive together, so it
was left out. Synthetic targets, on a development machine:

| Targets | One at a time | Batches | Slowest of 20 at once: one at a time | Batches |
|---------|---------------|---------|--------------------------------------|---------|
| 100 | 0.7 ms | 0.5 ms | 2.2 ms | 3.3 ms |
| 500 | 4.0 ms | 2.1 ms | 13 ms | 25 ms |
| 2000 | 15.7 ms | 7.4 ms | 83 ms | 93 ms |
| 5000 | 57.8 ms | 24.9 ms | 342 ms | 403 ms |

A run that takes longer than 750 ms, fails, or finds no snapshot falls back to
Essentials and editorial order.

## Rollout

Each step is a global variable, so none needs a deploy. Move on when the step
before it looks healthy.

1. Deploy and run the migrations. Guided Builder is on by default.
2. `MEFILE_SCORING_MODE` = `shadow`. Compare the `TagRecommendations shadow`
   log lines: how often the first card changes, and `ms`. Then set `on`.
3. `MEFILE_SUGGESTIONS_QAI` = `on`: Qai offers the shared menu of three.
4. `MEFILE_SUGGESTIONS_CONTEXTUAL` = `on`: one suggestion on Home, and one on
   Ads when it is empty.

To roll back, set `MEFILE_BUILDER_MODE` = `index`. The Index and all saved tags
are unaffected. The other three switches turn off by clearing them.

### What to watch

`mix qlarius.tag_suggestion_report --days 30` prints totals only:

| Measure | Where |
|---------|-------|
| Distinct non-skip topics, and MeFiles tagged on more than one day | report |
| Suggestions tagged, put off or abandoned, by channel | report |
| Skipped tags offered again: tagged or skipped again (`second_chances`) | report |
| MeFiles with an integrity warning (sample of up to 200) | report |
| Current offers per tagging MeFile | report |
| Rapid reversals: an answer swapped within 10 minutes | `qlarius.tagging.save` telemetry |
| Scoring latency and fallbacks | `qlarius.tag_recommendations.score` telemetry |

Saving a tag rewrites its row, so the report sees only the last save of each
one. Tagging days are therefore a slight undercount. Telemetry shows in
LiveDashboard and is not stored; a reversal rate over weeks needs a metrics
reporter. No measure holds a tag name, an answer or a MeFile id.

## Artwork

No artwork is generated in this work. The upload API and the prompt for other
agents are in [the trait agent guide](../../priv/agent_guides/traits.md).

## Sensitive tags wait for trust

Rules live in `Qlarius.YouData.TagRecommendations.Trust`. They limit what is
suggested. Every tag is always open in the Index.

| Level | Suggested in Builder when |
| --- | --- |
| Everyday | From the start |
| Personal | 10 topics tagged and 3 days since joining |
| Very personal | 25 topics, 14 days, and the Personal notice accepted |

- Skips do not count as tagged topics.
- Nothing about sensitivity sits on the page. Both conversations are modals,
  shown before the tag editor when a card is opened.
- The first Personal or Very personal tag opened anywhere, Index included, shows
  the notice from `Acknowledgements.notice/0`. "I understand" opens the editor
  and is saved as `personal_tags_accepted`. "Not now" saves nothing.
- Signup also shows the notice. Reading it there does not count as acceptance.
  Tapping it in an editor before this change does.
- The first Very personal card opened in Builder asks for a separate yes. "Not
  now" rests those suggestions for 30 days, then 180. A Very personal tag opened
  from the Index was the person's own choice, so it is not asked there.
- "Stop suggesting very personal tags", in the editor for such a tag, takes back
  the yes for 180 days.
- Sensitive cards carry the editor's dots and label. A set holds at most
  one, and it never opens the set unless nothing else is left.
- Home and Ads suggest Everyday tags only. Qai suggests Personal tags only
  after acceptance and never a Very personal one. The yes in Builder does not
  change what Qai or any assistant can see.
- Only Everyday tags count toward the Essentials.

The thresholds are starting points, not measured values.

Levels are in `priv/trait_copy/sensitivity_levels.json` (9 Very personal, 16
Personal). They are loaded in dev. For production, send the file to
`PATCH /api/admin/traits/bulk_rules` with `dry_run: true`, check that every item
says `updated`, then send it again without `dry_run`. `expect_trait_name` stops
an item whose id belongs to another trait there.
