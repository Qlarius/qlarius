# Designing traits and survey questions

Traits describe people (a MeFile). A parent trait (for example "Arts and
Crafts") has child traits (the answers, for example "Knitting"), one survey
question, and one survey answer per child.

## Discover first

- `GET /api/admin/trait_categories` for category ids.
- `GET /api/admin/traits?q=<name>` to check the parent does not already
  exist. If it does, reform it by id instead of creating a duplicate.
- `GET /api/admin/traits/:id` for its children, tag counts, and survey text.
- `GET /api/admin/traits_catalog` for the tags available when planning
  targeting. Parents and children, survey text, and search terms. No conflict
  links.
- `GET /api/admin/traits_catalog_with_relationships` is the same catalog plus
  `exclusive_child_ids` on each parent. Use it only when those links matter.

## Parent sensitivity

`sensitivity_score` describes how private a tag may feel to someone. It is
not a measure of protection and does not change who can see the tag.

- `0` Everyday (default)
- `1` Personal
- `2` Very personal

Read the score on each parent in the list, detail, and both catalogs.
`GET /api/admin/trait_search` also returns it separately from the ranking `score`.
Use `PATCH /api/admin/traits/:id` with the **parent** id and a JSON body such
as `{"sensitivity_score": 2}`. Send `{"sensitivity_score": 0}` to reset it.
Omit the key to leave it unchanged; `null` is invalid. In a design pack put
the score on `parent`, never on individual children.

To set many at once, use `PATCH /api/admin/traits/bulk_rules` with
`sensitivity_score` and `expect_trait_name` on each item. Send `dry_run: true`
first.

Choose a level from what the parent asks and the answers it offers:

- Very personal: health conditions, sexual orientation, gender identity,
  religion, politics.
- Personal: income, credit, race or ethnicity, children, body and weight,
  allergies, job seeking.
- Everyday: everything else.

Read the current scores first. Keep a score someone has already set, and show
the admin the changes you suggest before saving them.

What a level changes:

- Everyday tags are suggested from the start.
- Personal tags are suggested in Builder once someone has tagged 10 topics and
  joined at least 3 days ago. Opening the first one shows the sensitivity
  notice. Qai suggests them only after that notice is accepted.
- Very personal tags are suggested only in Builder, after 25 topics, 14 days
  and that acceptance. Opening the first one asks for a separate yes. They are
  also left out of the "Why you?" panel, need the wider data grant for
  assistants, and are answered in Builder rather than in chat.
- Only Everyday tags count toward the Essentials.

Every tag stays open in the Index at every level.

## Write with a design pack

`POST /api/admin/traits/design_packs` creates or reforms a parent, its
children, the survey question, and the answers in one transaction.

- `mode`: `create` or `reform` (reform needs `parent.id`).
- `parent`: `trait_name`, `input_type` (`single_select` or `multi_select`),
  `trait_category_id` or `category_name_hint`, `has_search_filter`.
- `parent.builder_headline`: the conversational version of the question for the
  Builder card. Write one for every new parent. See "Builder cards" for the
  style.
- `survey_question.text`: the full question, shown in the Edit Tag window.
- `children[]`: `trait_name`, `survey_answer_text`, `display_order`, and `id`
  when reforming an existing child.
- `children[].is_exclusive`: optional warning flag for non-skip answers like "None".
- `deactivate_missing_children`: `true` to retire children you left out.
  Their MeFile tags stay.
- `dry_run: true`: validate and compute the would-be pack result, then roll it back and write nothing.
- `search_terms` on `parent` and on each child (optional, see below).

## Search terms

Builder search and assistants' `search_traits` match trait names, category
names, and each trait's `search_terms`: extra words people use for the same
thing. "pottery" already finds Arts and Crafts through its Pottery child;
`search_terms: ["ceramics", "clay", "wheel throwing"]` on that child makes
those words find it too.

- Put a term on the child it means (Pottery), or on the parent when it means
  the whole topic ("crafting" on Arts and Crafts).
- A list of strings, or one comma-separated string. Terms are lowercased,
  trimmed and deduplicated; at most 20 per trait, 60 characters each. Sending
  `search_terms` replaces the list; `[]` or `null` clears it; leaving the key
  out keeps it.
- Write them in a design pack, `PATCH /api/admin/traits/:id` (parent),
  `PATCH /api/admin/traits/:id/children/:child_id` (child), or with new
  children on `POST /api/admin/traits/:id/children`. Reads return them as
  `search_terms`, including `GET /api/admin/traits_catalog` (on each parent
  and each child).
- Propose terms whenever you create or reform a trait: synonyms, everyday
  phrasing, and common misspellings a person would type. Skip words that
  belong to a different trait, and don't repeat the trait's own name.
- A term is how a short or ambiguous word finds the right trait. "pot" is a
  prefix of Pottery, so Cannabis needs `search_terms: ["pot"]` to outrank it.
  The same for "car" (Cards, Career), "cat" (anything starting with those
  letters), "trans" (Transmission).

## How search ranks

`GET /api/admin/trait_search?q=pottery&scope=builder` returns the Builder's
ranking (traits in an active survey, top 15). A parent whose question is on
an active survey is included even when that parent's `is_active` flag is
false, which is how the survey screen already decides the topic is taggable.
A child still has to be active. `scope=all` (the default) returns Qai's
`search_traits` ranking (every trait with `is_active` true, top 10). Each
result includes `score`, `tag_count`, and `matches` (the field and tier each
query word hit). When the topic name and a value tie, `matches` names the
topic.

Query words under 3 characters are dropped, except a word that is all digits
("420"). A trailing "s" is stripped, and a word ending in "ies" is also tried
as "y" ("dispensaries" finds "dispensary").

Each word scores the best hit on a name, a meta tag (`meta_1`, `meta_2`, or
`meta_3`), or a search term. Those three count the same at the same tier.
On a tie the result reports a search term ahead of a meta tag, and a meta
tag ahead of the name. Highest tier first:

1. Exact match on a search term, a meta tag, or the full trait or child name.
2. A whole word inside a name, meta tag, or search term.
3. A prefix of a word, so "vet" finds "veterinary" but not "corvette".
4. A substring anywhere in the text, only for query words of 5 or more
   characters. Shorter words do not match inside unrelated words, so "cat"
   does not find Education, Location, or Vacation.

A category name is the weakest hit, below all four. A topic whose own name
contains the query is listed first, then one whose child name contains it,
then one whose meta tag contains it, then a search term or category. Inside
that group, ties go to the parent with more MeFile tags, then to the name A
to Z. A child hit counts toward its parent, and the parent's tag total is
the one that breaks the tie.

## The skip answer

Every parent keeps one child flagged `is_skipped_tag`, shown to people as
Skip, unless the parent is zip or `skip_exempt`. Age, Sex (Bio), Home Zip, and
Days From Birthday are exempt, and so is every zip parent.
`GET /api/admin/traits/:id` shows `skip_exempt`. You do not need to include the skip: if no child is flagged, one
named "Prefer not to say" is added and returned as `inserted_children`. An
empty list means nothing new was inserted. To use your own wording, include
a child with `is_skipped_tag: true`. A child named "Prefer not to say"
without the flag is a normal answer. A flagged skip is always exclusive.

## Protected parents

Age and zip parents reject child changes and input type changes unless
`force` is true. Do not send `force` unless the admin asks.

## Tag quality

A tag that has values shows a light. Green means nothing is wrong, including
a parent with no rules. A tag with no values shows no light. You set the
rules; the app does not invent them.

Read before you write.

- `GET /api/admin/traits?q=` to find the parents and children. Use ids from
  the catalog, never names, when you write.
- `GET /api/admin/traits/:id` shows the parent's count and freshness rules
  and the relationships already on it or its children. Do not create a
  relationship that is already there.
- Age and zip are protected. Set their freshness days (a zip change should
  ripen) and do not send `force`.

### Counts, on multi-select parents only

`PATCH /api/admin/traits/:id` with `ideal_min_tags`, `ideal_max_tags`, and
`hard_max_tags`. Sending a field replaces it; `null` clears it; leaving the
key out keeps it.

- Set them when a parent has enough children that picking all of them would
  look like padding. A parent with 30 children whose honest answers cluster
  around 3 to 8 gets `ideal_min_tags: 3`, `ideal_max_tags: 8`,
  `hard_max_tags: 15` (or whatever the catalog supports).
- Leave all three null when any count is honest: a short list, or a list
  where selecting every child is reasonable.
- Do not send count fields for a single-select parent or for a child. Those
  saves are rejected. A skip does not count toward the minimum, and a parent
  whose only answer is a skip stays neutral.
- Inside the ideal range, inclusive, is green. Below the minimum is yellow
  ("Fewer than usual"). Above the maximum but at or under the hard maximum
  is yellow. When both an ideal minimum and maximum are set, it reads
  "{min}–{max} works best. Keep more and confirm only if every choice is truly accurate."
  Otherwise it reads "For best results, consider selecting fewer tag values."
  Over the hard maximum is red. When both bounds are set, it reads
  "{min}–{max} works best. Keep these and confirm only if every choice is truly accurate."
  Otherwise it reads "Too many selected. Advertisers will likely suspect and exclude."
  followed by the limit when one is set.
- Those ranges are estimates. On a too-many warning, yellow or red, the
  person can tap "Confirm accuracy" after reading that a wide set can work
  against them. The tag goes green. The warning stays on the sheet,
  with a badge "Confirmed as accurate {date}", so they can still read it.
  "Remove confirmation" deletes that override and brings the warning back.
  "Fewer than usual" has no such button. Saving that parent replaces its
  tags and deletes the confirmation, even when the values are the same.
  It also ends after the parent's `stale_days`, counted
  from the tap. If `stale_days` is null, only a save clears it.
- A tag that has a warning or a confirmation opens as Review tag. The guidance
  is shown, and the question and the answers are not. Cancel closes it.
  Edit tag opens the answers, with Cancel and Save. Confirm accuracy, when
  the warning can be kept, records the override and closes the sheet. A tag
  with no warning opens straight on Edit tag.

### Freshness, on any parent

The same PATCH, with `unripe_days`, `ripen_days`, `stale_days`, and
`expired_days`. Any of them may be null.

- A fact that changes slowly (a degree, a childhood activity) gets a long
  `stale_days` and usually no `expired_days`, so it goes yellow and stays
  yellow.
- A fact that goes out of date (income, zip, job, address) gets a shorter
  `stale_days` and an `expired_days` after it.
- A fact that is untrustworthy right after a change (zip) gets `unripe_days`
  and `ripen_days`. Leave `unripe_days` null when new data is only mildly
  untrusted. Until `ripen_days` (or `unripe_days`, when ripen is null), the
  light stays green. The edit sheet warns that some marketers will wait
  until the tag is ripe before they target it.
- Order must be `unripe_days <= ripen_days < stale_days <= expired_days`
  for the values that are set. A save replaces the parent's tags, even
  when the values are the same, so the clock restarts from that save.

### Relationships

`POST /api/admin/trait_relationships` with `trait_id`, `related_trait_id`,
`kind` (`conflicts`, `requires`, `excludes`, or `prerequisite`), an optional `severity`
(`hard` or `soft`; conflicts and excludes), and an optional `note`.
`DELETE /api/admin/trait_relationships/:id` removes one.
`GET /api/admin/trait_relationships?trait_id=` lists the ones touching a
trait; add `direction=from` or `direction=to` to see only the rows where
that trait (or its children) is the subject or the object.

`conflicts` and `requires` are integrity checks on saved answers. `excludes`
is advice for marketers, never an integrity check. `prerequisite` controls
whether a follow-on question applies and flags saved answers that no longer apply.

- `conflicts` points both ways. Store it once; the API keeps the two ids in
  a fixed order. Use it for values that cannot both be true, including
  "this child conflicts with any value of that parent" by passing the
  parent id. `severity` defaults to `hard`, which is red. `soft` is yellow.
  With no note, a soft link reads "{value} ({parent}) is unusual with
  {other}. Keep both if accurate." A `note` replaces that sentence. Do not
  rewrite notes that are already stored. A stored note of the form
  "{a} can't be combined with {b}." is shown as
  "{a} combined with {b} does not make sense."
- A person who sees a hard or soft conflict can tap "Confirm accuracy" and
  keep both answers. That pair goes green. The conflict sentence stays on
  the edit sheet, with a badge "Confirmed as accurate {date}", and stops
  coloring the tag. "Remove confirmation" deletes that override.
  Saving either parent replaces its tags and deletes the confirmation,
  even when the values are the same. It also ends after the shorter `stale_days` of
  the two parents, counted from the tap. If neither parent has `stale_days`,
  only a save clears it. Confirming a pair does not change ad targeting.
- `requires` is yellow and points one way: the first trait needs the second.
  Use it when one tag is incomplete without another ("working on my golf
  game" requires Golf under Activities).
- Relate the specific children when the clash is between values, and a
  parent when any of its values is enough.
- Write a `note` whenever the trait names alone would not explain the
  problem.
- Do not relate a trait to itself, and do not invent traits to relate. If
  the other side does not exist yet, skip it and say so.
- A link is still saved when it looks odd. Read `warnings`. You will see one
  when a child conflicts with its own parent, when two children of a
  single-select parent conflict, when either side is inactive or is a skip,
  or when the same pair already has the other kind of link.

### Prerequisites: build a Golf follow-on

1. Use `GET /api/admin/trait_search?q=golf` and the matching
   `GET /api/admin/traits/:id` records to identify the active **Golf** answer
   under **Activities** and the **Golf handicap** parent, if it exists. Confirm
   the names and parentage; don't match by a name fragment alone.
2. Use `POST /api/admin/traits/design_packs` to create or reform the follow-on,
   its survey question and answer choices. Set `parent.builder_headline` to
   a short question such as “What's your golf handicap?” Preview with
   `dry_run: true` before applying the pack, then read the saved parent ID.
3. Use `POST /api/admin/trait_relationships/bulk` with a `create` item containing
   `trait_id` (Golf handicap **parent** ID), `related_trait_id` (Golf **answer**
   ID), and `kind: "prerequisite"`. Preview with `dry_run: true`; inspect the
   returned rows and warnings, then submit without dry run.
4. Verify with `GET /api/admin/trait_relationships?trait_id=<follow_on_id>&kind=prerequisite&direction=from`.
   The relationship catalog also lists `prerequisite_answer_ids` for each parent.

Use one link per alternative answer: **any** active qualifying answer is
enough. Only link to a specific active, non-Skip answer under another parent.
Don't use `requires` for this: it flags missing companion tags but doesn't
control what questions appear or count. A saved follow-on with no current
prerequisite stays editable and shows red under **Needs attention**.

To replace a prerequisite, put the old link ID in `delete` and the new link in
`create` in one bulk request. Removing the last link makes the question apply
to everyone; only do that intentionally with `make_unconditional: true` on
the bulk request (or on the single DELETE). Retiring an answer does not remove
its link. If the follow-on also requires the prerequisite in targeting, turn
off that setting before removing the final link. Keep sensitive triggers such
as Gender Identity out of campaign targeting.

For a first rollout, verify the Golf example in Guided and Index on two test
MeFiles, one with the exact Golf answer and one without it. For clothing sizes,
confirm each active size parent and its intended trigger answer IDs in Trait
Manager or the API before linking. Don't infer mappings from names or use IDs
from another environment. Keep the targeting opt-in off for these sizing rules.

Set `prerequisite_for_targeting: true` on the follow-on with a parent PATCH
or a bulk-rules update only if campaign matching must also enforce the rule.
Every band using the follow-on then needs a separate Include group that
guarantees a qualifying trigger. If the API reports incompatible bands, leave
the audience unchanged and surface the affected bands for correction.

### Excludes: who a marketer will not want

`excludes` is directed and reads "a marketer who targets `trait_id` will
(`hard`) or may (`soft`) want to keep out people who hold
`related_trait_id`". It drives the Anti-Trait Group suggestions a marketer
sees while building a target, and nothing else: tag quality ignores it, the
MeFile owner never sees it, and a target is never marked wrong for leaving
it unanswered. The marketer can decline every suggestion.

- Direction matters, and the reverse is usually false. A burger place will
  not want vegans (`Hamburgers excludes Vegan`, hard). A vegan restaurant
  may still welcome burger eaters, so do not store `Vegan excludes
  Hamburgers` unless that is true on its own. Store each direction only when
  it stands alone.
- `hard` ("will not want") is for answers that make the product pointless
  to the person: dietary and ethical rules, allergies, legal age, owning no
  car for an auto part. `soft` ("may not want") is for habits and tastes
  that often, not always, rule the product out. When unsure, use `soft` or
  leave it out. An over-eager row costs a marketer reach they wanted.
- `note` here is for the marketer, one short reason: "Vegans eat no
  seafood". It shows under the suggested answer.
- Relate the specific answers. `Hamburgers excludes Vegan` says more than
  `Fast Food Preferences excludes Typical Daily Diet`, and the suggestion
  can name both sides. Do not point a trait at an answer under its own
  parent; that is a `conflicts` row in disguise and is reported as a
  warning (`excludes an answer under its own parent`).
- `warnings` for excludes also flag a reverse row that already exists
  (`the reverse excludes row is also present`) and a pair that also
  `conflicts`. Both are saved; read them and decide.
- Read `GET /api/admin/trait_relationships?trait_id=<parent>&kind=excludes&direction=from`
  before adding: it lists what that family already keeps out.

Checklist for a new product category: list the answers an honest buyer
holds; for each, ask which answers elsewhere in the catalog make the buyer
impossible (hard) or unlikely (soft); store those rows from the buyer's
answer to the other answer; stop there. Do not add the reverse to be tidy.

## Exclusive answers

`is_exclusive` on a child is a warning flag. A skip is always flagged. When a
person holds that answer and another answer under the same parent, the tag
shows yellow: "exclusive answer combined with other answers". Saving does
not remove either tag. Leave the cleanup to the person.

Set or clear the flag with `PATCH /api/admin/traits/:child_id` (or with a design pack):

```json
{"is_exclusive": true}
```

A skip stays a normal tag. Trait groups and targets match it, tag counts
include it, and its freshness clock still runs. The only definition of a
skip is `is_skipped_tag`. Do not treat a name like "Rather not say" as a
skip unless that flag is set.

A parent whose only tag is a skip fills the hole with the tag border color.
Freshness can still color that hole yellow or red. A skip does not count toward ideal or hard
limits, does not satisfy a `requires` link, and does not trigger a
`conflicts` link.

To define exclusivity with links, `POST /api/admin/traits/:parent_id/children/:child_id/make_exclusive`.
That adds a `conflicts` link between the child and every other active non-skip sibling,
and skips links that already exist. Optional body: `{"note": "...", "include_inactive": false, "exclude_skip": true}`.
Set `exclude_skip: false` only to keep or create links involving the skip answer.
The response has `created`, `skipped`, and `relationship_ids`.
`POST .../unmake_exclusive` removes only the `conflicts` links between that
child and its siblings.

`exclusive_child_ids` on `GET /api/admin/traits/:id` and on
`GET /api/admin/traits_catalog_with_relationships` lists children that
conflict with every other active non-skip sibling. The plain
`traits_catalog` leaves that out.

When a design pack or `POST /traits/:id/children` adds a child, and a sibling
already conflicts with all the other active children, the new child gets that
conflict too. Those links come back as `inserted_relationships`. Packs do this
unless `extend_exclusive_conflicts` is false. It defaults to true.

## Bulk writes

Each of these is one write against the rate limit, up to 1,000 operations,
in one transaction. `dry_run: true` returns the same per-item results and
writes nothing. If any item is an error, nothing is written.

`POST /api/admin/trait_relationships/bulk`

```json
{"create": [{"trait_id": 1, "related_trait_id": 2, "type": "conflicts", "severity": "soft", "note": "..."}], "delete": [10, {"trait_id": 3, "related_trait_id": 4, "type": "requires"}], "dry_run": false}
```

`type` and `kind` are the same field (`conflicts`, `requires`, or
`excludes`). `severity` is `hard` or `soft` and applies to conflicts and
excludes; leave it out for hard. Each result is `created`, `exists`,
`deleted`, `not_found`, or `error`, and created or existing links include
the same `warnings` as a single POST. `excludes` rows keep `trait_id` and
`related_trait_id` exactly as sent; `conflicts` rows are stored in a fixed
order because they have no direction.

```json
{"create": [
  {"trait_id": 1, "related_trait_id": 2, "type": "excludes", "note": "Vegans eat no seafood"},
  {"trait_id": 1, "related_trait_id": 3, "type": "excludes", "severity": "soft", "note": "Steak-and-potatoes eaters rarely order sushi"}
], "dry_run": true}
```

`PATCH /api/admin/trait_relationships/:id` changes `note`, `type`, or
`severity` in place. Leave a key out to keep it. `null` clears a note.
`severity` left out stays as it is. `requires` ignores `severity`.

`PATCH /api/admin/traits/bulk_rules`

```json
{"items": [{"trait_id": 1, "ideal_min_tags": 2, "nudge_text": "Your tastes may have changed since you skipped this one."}], "dry_run": false}
```

Same rules as a single parent PATCH. A missing field is kept. `null` clears
it. Count rules on a child or a non-multi-select parent are an error for that
item. This does not insert a skip child.

`PATCH /api/admin/traits/bulk_search_terms`

```json
{"items": [{"trait_id": 1, "search_terms": ["clay"]}, {"trait_id": 1, "child_id": 2, "search_terms": ["wheel"]}], "dry_run": false}
```

Replaces each list the way a single PATCH does. No skip child is inserted.

`GET /api/admin/trait_relationships?parent_id=` returns the links among that
parent's children. Add `type=conflicts`, `type=requires`, or `type=excludes`
to filter. `trait_id` still lists every link touching that trait or, for a
parent, its children; `direction=from` keeps the rows where they are the
subject (`trait_id`), `direction=to` the rows where they are the object
(`related_trait_id`). Direction is only meaningful for `requires` and
`excludes`.

`GET /api/admin/audit_log?trait_id=` is read-only. Each row has the actor
label, the time, and the before and after values for relationship, rule,
sensitivity, and search-term changes. The `sensitivity_score` action records
actual changes, including resets to zero.

## Nudges

`nudge_text` on a parent is one plain sentence about why the tag is worth
another look, such as "Your tastes may have changed since you skipped this
one." Like card text, it never promises ads, offers or money. After a skip
ages past `ripen_days`, the Builder shows that sentence once. A later save of
the skip can earn one more showing after it ripens again. Leave `nudge_text`
blank to stay quiet. People can always skip again.

Set `skip_exempt` on a parent that must be answered, so it never receives
an automatic skip.

## Builder cards

Builder shows a parent as a card with a question. These optional fields on a
parent change that card and nothing else. The survey question keeps its own
wording in the Edit Tag window. Send the fields with
`PATCH /api/admin/traits/:id`, on `parent` in a design pack, or for many
parents at once with `PATCH /api/admin/traits/bulk_rules`.

- `builder_headline` (up to 90 characters): a short, natural question, such as
  "How do you usually get around?". Blank uses the survey question as plain
  text. The headline is the only text on the card, so it has to stand alone.
  Never promise ads, offers or money for an answer, and never hint at which
  answer is wanted.
- `builder_description` (up to 160 characters): stored but not shown. Leave it
  out.
- The card's Skip button saves the parent's `is_skipped_tag` child. A parent
  without one, or with `skip_exempt`, shows no Skip.
- `builder_enabled`: `false` keeps the parent out of suggestions. People can
  still find it in the Index and in search.

Omit a key to leave it alone. `null` clears the two text fields.

To write or revise card text:

1. `GET /api/admin/traits?missing_builder_headline=true` lists parents without
   a headline. Leave the filter off for all of them. Each row has the three
   fields and `question_text`, the survey question as plain text. Read
   `GET /api/admin/traits/:id` for the answers: the headline has to fit all of
   them. Write from the question and answers this API returns, never from copy
   written for another system.
2. Send the text with `"dry_run": true` first, then without it. It is all or
   nothing: one bad item stops the whole request.

```json
{"items": [{"trait_id": 1, "expect_trait_name": "<trait_name from this system>",
  "builder_headline": "How do you usually get around?"}], "dry_run": true}
```

`expect_trait_name` is optional. When sent, the item is an error unless it is
that trait's exact name. Always send it: it catches a wrong id.
Changes appear in the audit log as `rules`.

Writing style:

- Rewrite the survey question the way a friend would ask it. Keep its meaning
  and its scope, such as "currently" or "in your household", when the answers
  depend on it.
- Ask one natural question. No "Select all that apply" or "Which of the
  following".
- Leave out "more than one is fine" and other directions. The full survey
  question is in the Edit Tag window.
- One card is one tag, however many values it holds. Say "tag" for the card, and
  "tags" only for several cards.
- Never "tell us" or "get to know you". People are building their own data, not
  disclosing it to anyone.
- For health, money, faith, politics and identity, be plain and neutral. No
  jokes, and leave room for "none", as in "if any".

Before and after. These show the style; they are not questions to look for:

| Survey question | `builder_headline` |
| --- | --- |
| Which of the following do you typically use for transportation? (Select all that apply.) | How do you usually get around? |
| Indicate the musical instrument(s) you currently play. | What instruments do you play these days? |
| On average, how many books do you read per year? | How many books do you read a year? |
| Which of the following best describes your current level of religious observance? | How big a part does faith play in your life, if any? |

### Category artwork

Artwork belongs to a trait category, one image per theme. It is optional: a
card without it is complete.

An admin can add, preview, replace and remove it at
`/admin/trait_categories/:id/edit`. The API below stores the same images.

- `GET /api/admin/trait_categories/:id/artwork` lists what is stored.
- `PUT /api/admin/trait_categories/:id/artwork/:theme` adds or replaces it.
  `theme` is `light` or `dark`. Send multipart form data with the file in
  `image`:
  `curl -X PUT -H "Authorization: Bearer $TOKEN" -F image=@food.png .../artwork/light`
- `DELETE /api/admin/trait_categories/:id/artwork/:theme` removes it.

The file must be a square PNG or WebP, 96 to 1024 px on each side, 512 KB or
smaller. The type is read from the file itself. SVG is refused. If only one
theme is stored, both themes use it. The response has a `url` that changes
whenever the image does.

Prompt for the artist or image agent, with the category name filled in:

> Illustrate **{category}** with one recognizable everyday object. Match the
> YouData ESSENTIALS nudge's silhouette, rounded forms and visual weight. Use
> YouData lavender #8585AD, #D5D5E7 highlights and #45455C shadows. Center on a
> transparent square with generous padding. Keep it legible at 48 px on light
> and dark panels. No lettering, logos, answer cues or money imagery. Export an
> optimized 512 px PNG.

The style reference is `/images/nudges/essentials.svg` on this host.

## Integrity report

`GET /api/admin/traits/integrity_report` reads the catalog and writes
nothing. `skip_rate_threshold` defaults to 15 (percent). A value of 1 or
less is a ratio.

`summary` counts issues per check. `issues` is one row per problem, with
the trait id, name, parent, tag count, and severity. `skip_monitoring`
lists each answered parent with its skip count, skip rate (skips divided
by everyone who answered), skips in the last 30 and 90 days, and the
survey name. A rate above the threshold is `review_wording` and also an
issue: the question may need different wording. Sort your review by skip
rate.

`excludes` reports the health of the `excludes` rows that drive Anti-Trait
Group suggestions. `total` is the row count. `dead` rows have an inactive
trait on either side and can never fire. `symmetric` rows exist in both
directions; one of them is usually wrong (see Excludes above). `unused`
rows have a subject that sits in no active include group, so no marketer
has ever seen the suggestion; that is informational, not an error.
`over_constraining` rows are hard rows where more than half the people who
hold the subject also hold the excluded answer (`subject_holders`,
`also_hold_excluded`); confirming one would gut a target, so consider
`soft` or removal. Every row carries `relationship_id`, both trait ids and
names, `severity`, and `note`.

`confirmed_overrides` lists links and parents that people are currently
confirming, highest count first. A conflict row has `relationship_id`, both
trait ids, `severity`, and `count`. A count row has the parent `trait_id`
and `count`. A link people often confirm should be softened or removed. A
parent people often confirm should have a wider range. These are not
catalog issues. The report does not delete expired confirmations; a row
older than the relevant `stale_days` is left out of the count.

The checks are:

- an active child named like a skip ("rather not say", "prefer not to say",
  "prefer not say", "decline") that is not flagged, on a parent that
  already has a flagged skip
- an active parent with no active flagged skip, other than zip and
  `skip_exempt`
- more than one active flagged skip on a parent
- a flagged skip that is not last, or two children with the same
  `display_order`
- an active parent on no active survey
- a name containing TEST, placeholder, or lorem
- a child with a blank survey answer
- leftover survey wording: "click Add/Update", a `<br`, or a double space
- a search term that repeats the trait's own name, or the same term on
  more than three parents
- a relationship that points at an inactive trait, conflicts inside a
  family, a pair that has both kinds, an `excludes` row aimed at an answer
  under its own parent, or an `excludes` row whose reverse is also stored
- count or freshness values that contradict each other, including count
  rules on a parent that is not multi-select
- a skip rate above the threshold

