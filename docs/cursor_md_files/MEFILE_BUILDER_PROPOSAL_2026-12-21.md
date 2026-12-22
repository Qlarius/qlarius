# MeFile Builder — Product & UX Proposal

I would make one fundamental shift in how we think about the MeFile:

**The MeFile isn't a survey to complete. It's a living profile that becomes more valuable over time.**

The Builder should feel like a personalized discovery experience. Something consumers might actually enjoy spending 30 seconds with whenever they visit Qadabra.

The best session might be three tags. Or one. Or twenty, if they're in the mood.

I've reviewed the current Builder, Qai prioritization logic, campaign matching engine, tag quality system, and onboarding flows. There's already a surprisingly good foundation for this.

---

# 1. Builder vs. Index

Keep `/me_file_builder` as the destination, with the page titled **MeFile Builder** and a two-option pill selector at the top.

- **Builder** — Personalized, guided, cross-category suggestions. Default.
- **Index** — The existing category and survey browsing experience.

Builder answers *"What should I tag next?"*

Index answers *"I know what I want to tag. Where is it?"*

Keep search available from either experience. Preserve existing survey, trait, and Qai suggestion deep links so users can still land directly where intended.

I would also keep the current tag/list display preference independent of the Builder/Index selection.

---

# 2. UX alternatives

## Option A — The Spotlight

One prominent, beautifully designed question card at a time.

The card contains:

- A small, colorful topic illustration.
- A conversational question in large type.
- A short explanation of why answering might be useful.
- A prominent **Add tags** button.
- A quieter **Maybe later** action.

For example:

> **Your Home**
>
> ## Any pets sharing your space?
>
> Tell us about your furry, feathered or scaly companions.
>
> Adding this could help match you with relevant products and sponsorships.
>
> **Add tags**　　Maybe later

Tapping the card opens the existing Edit Tag modal.

After saving, the card transitions into a confirmation state before offering another topic.

**Advantages**
- Extremely low cognitive load.
- Excellent mobile experience.
- Plenty of room for personality and illustration.
- Closely parallels Qai's conversational experience.

**Disadvantages**
- If the suggestion doesn't resonate, the whole screen feels irrelevant.
- Repeatedly advancing through cards could start feeling like a questionnaire.

I'd particularly like this approach for a new consumer's first Builder visit.

---

## Option B — The Personalized Mix

Present a small collection of three to five recommended questions from different categories.

Each is an independently actionable card, with a distinct illustration and conversational prompt.

An illustrative selection:

> **ESSENTIALS**
>
> **What's your living situation?**
>
> A great starting point for personalizing your matches.

> **Food & Dining**
>
> **What's typically on your plate?**
>
> Tell us a little about your everyday diet.

> **Entertainment**
>
> **What are you watching these days?**
>
> Add your favorite streaming services.

> **Travel**
>
> **Any trips on the horizon?**
>
> Let us know what's on your travel radar.

Below the cards:

**Show me something different**　↻

The consumer can answer whichever question catches their attention.

**Advantages**
- Gives consumers agency.
- Cross-category variety prevents fatigue.
- Makes the breadth of the MeFile more discoverable.
- Works particularly well on tablet and desktop.

**Disadvantages**
- Slightly more decision-making.
- Less control over which high-value question gets answered first.

---

## Option C — Spotlight + Personalized Mix (Recommended)

Combine the first two approaches.

One featured recommendation, followed by two or three smaller alternatives.

The screen hierarchy would be:

1. MeFile Builder title.
2. Builder / Index pill selector.
3. Short, friendly introduction.
4. Featured recommendation.
5. Two or three alternative topic cards.
6. Shuffle and optional exit actions.

The featured card gets the strongest recommendation. The other cards ensure the consumer never feels trapped by that recommendation.

Example introductory copy:

> **Let's make your MeFile more you.**
>
> Pick anything that interests you. Every tag helps us get to know you a little better.

Featured card:

> **A great place to start**
>
> **What's your ride?**
>
> Tell us how you usually get around. It could help us find more relevant sponsors for you.
>
> **Add tags →**　　Maybe later

Alternative cards:

- **What's your ideal weekend?** — Interests
- **Any pets at home?** — Your Home
- **Where do you like to shop?** — Shopping

Then:

**Shuffle suggestions**　↻

This gives us the intelligence of a guided experience with the freedom of browsing.

On mobile, I'd aim to show the featured card and at least the beginning of the alternatives without scrolling. On desktop, the featured card could occupy the left side, with alternatives stacked on the right.

---

## Option D — The Conversation

A more ambitious alternative would make the Builder feel like an asynchronous conversation with Qai, without requiring the consumer to actually chat.

> **Qai**
>
> Here's something that might help me find more relevant sponsorships for you.
>
> **How do you usually get your groceries?**
>
> **Choose your tags**　　Something else

Qai could provide a little contextual personality as the session progresses.

> Nice! That's useful. Want to tell me a little about your travel interests?

This creates continuity between Qai and Builder, but I wouldn't make it the sole experience. Some consumers will prefer a straightforward interface to an AI personality.

I would introduce Qai as an optional guide within Option C.

---

# 3. Make the experience feel rewarding

The reward should come from the feeling of improving something personal, rather than accumulating points for completing chores.

## Immediate feedback

When the consumer saves the existing Edit Tag modal:

1. Close the modal.
2. Briefly animate the originating card.
3. Replace the question with the newly created tag chips.
4. Display a checkmark and encouraging message.
5. Offer the next opportunity without forcing it.

For example:

> ✓ **Nice!**
>
> Pets
>
> Dog　Cat
>
> Your MeFile is looking a little more like you.

Or:

> ✓ **Good stuff.**
>
> We're checking for new matches using your updated MeFile.

The actual tag chips are important. They provide a tangible visual representation of what the consumer just accomplished.

## Vary the feedback

I would create several families of confirmation messages.

**Quick confirmations**
- Nice!
- Got it!
- Looking good.
- That's in your MeFile.
- A little more you.

**Matching-oriented**
- Good stuff. We're checking for new matches.
- That could help us find more relevant sponsorships.
- Your new tags are ready to help personalize your matches.

**Milestone-oriented**
- Your first five topics are tagged!
- You've covered your ESSENTIALS. Nice work.
- That's three new topics today. A great little update.

**Session-ending**
- Great place to leave it. Come back anytime.
- Every little bit helps. You're all set for now.
- Nice progress. We'll have more ideas next time.

I'd avoid promising that sponsorships will arrive soon unless we have evidence that they actually will.

## The most powerful feedback: real matches

This is where Qlarius can make the experience genuinely compelling.

The current application already schedules matching after a successful tag save:

- `lib/qlarius/youdata/mefiles.ex:379`
- `lib/qlarius/jobs/sync_mefile_to_target_populations_worker.ex:42`

When that process results in newly available offers, Builder could display:

> **You've got new matches!**
>
> 3 new sponsorships are available.
>
> **View sponsorships →**

This is much more motivating than artificial gamification. It demonstrates the actual value of the MeFile.

We should distinguish newly observed offers from offers demonstrably caused by a particular tag before claiming attribution.

---

# 4. Visual design direction

I would give Builder a slightly more playful personality than the existing Index while preserving the YouData design language.

### Recommended design elements

- Generous whitespace.
- Large, conversational question typography.
- Softly tinted topic illustrations.
- Small category labels.
- Rounded action pills.
- Existing MeFile tag chips for confirmation.
- Subtle transitions between suggestions.
- A single prominent action per card.
- Existing mobile surface panels and dark-mode conventions.

I'd explore a collection of simple, distinctive illustrations for major topic categories: a suitcase, houseplant, headphones, shopping bag, bicycle, coffee cup, dog, etc.

These could be reusable throughout YouData and Qai.

The visual inspiration should be somewhere between a personalized discovery feed and a beautifully designed conversation card.

### Things I would avoid

- A giant overall MeFile completion percentage.
- Endless scrolling questions.
- Required daily streaks.
- Red indicators for unanswered questions.
- Countdown timers.
- Artificial scarcity.
- Automatically opening the next modal.
- Excessive confetti or animation.
- Showing hundreds of unanswered traits.

The Index can retain its factual completion indicators. Builder should emphasize opportunities, not deficiencies.

---

# 5. Design for short sessions

I would establish a concept of **small, satisfying sessions** rather than continuous survey progression.

### First visit

Prioritize easy, approachable ESSENTIALS questions.

After approximately three successful answers:

> **That's a great start!**
>
> You've added three new topics to your MeFile. We'll keep looking for matches as new sponsorships become available.
>
> **Done for now**　　Keep going

### Returning visits

Introduce a small, fresh selection based on what's changed since the last visit.

> **A few ideas for you**
>
> Here are some topics that could make your matches more relevant.

### Established MeFiles

Shift toward new matching opportunities, relevant interests, and occasional opportunities to refresh outdated information.

> **Something new to explore**
>
> We've picked a few more topics that might be useful to you.

The experience should progressively change as the MeFile matures.

### Give consumers meaningful controls

I would distinguish four actions:

- **Maybe later** — Temporarily suppress this suggestion.
- **Not interested** — Stop proactively suggesting this topic.
- **Shuffle** — Show a different collection without treating the previous suggestions as rejected.
- **Done for now** — End the session positively and pause proactive tagging prompts.

Importantly, **Maybe later should not create a Skip tag.**

The current application treats Skip as an actual saved MeFile answer. Builder needs a separate mechanism for deferring recommendations without modifying the MeFile.

The existing `Qlarius.YouData.TraitNudges` system already provides a useful precedent for timed reintroduction of skipped questions.

---

# 6. The intelligence behind Builder

This is where I would invest the most effort.

The important question is not simply:

> Which tags are advertisers targeting most frequently?

It is:

> **Which unanswered question is most likely to create meaningful additional value for this particular consumer, with the least friction?**

Those are very different ranking problems.

## We already have a starting point

The existing module:

`lib/qlarius/qai/tag_priorities.ex`

already performs several critical functions:

- Identifies unanswered parent traits.
- Identifies ESSENTIALS survey traits.
- Counts live campaigns targeting each trait.
- Excludes inactive and inappropriate proactive suggestions.
- Respects Qai's access permissions and sensitivity policies.
- Generates direct Builder links.
- Supports category-specific prioritization.

Currently, its ordering is essentially:

1. ESSENTIALS, in survey order.
2. Traits targeted by live campaigns, by campaign count.
3. Remaining surveyed traits, by display order.

That's a solid foundation, but the campaign demand calculation is global rather than personalized.

I would evolve this into a shared **MeFile recommendation engine**.

---

# 7. Personalized matching opportunity scoring

## Signal A — ESSENTIALS

ESSENTIALS represents our editorial judgment about which information has lasting matching value.

Give these traits a substantial initial advantage, particularly for new MeFiles.

However, I wouldn't require a consumer to finish ESSENTIALS before seeing other recommendations.

If a particularly valuable matching opportunity exists elsewhere, surface it.

ESSENTIALS should be a strong preference, not a gate.

## Signal B — Near-match opportunities

**This is potentially the most valuable improvement to the entire system.**

Qlarius already has a sophisticated targeting structure involving target bands, include trait groups, and anti-trait groups.

The matching logic is defined in:

`lib/qlarius/sponster/campaigns/band_match.ex`

Consider an illustrative campaign targeting consumers who:

- Live in Texas.
- Are between 25 and 45.
- Own a dog.
- Own their home.

Suppose the MeFile already satisfies the first, second, and fourth conditions, but has never answered Pets.

Pets is now an extremely valuable question to ask this consumer.

The consumer might or might not own a dog. We don't know. But answering that question could complete the match.

Meanwhile, another consumer whose existing tags already rule them out of that campaign should receive no additional recommendation priority from it.

This is the difference between **general campaign demand** and **personalized matching opportunity**.

### How I would calculate it

For each relevant target band:

1. Identify already satisfied include groups.
2. Identify unsatisfied include groups.
3. Eliminate bands disqualified by existing anti-trait matches.
4. Eliminate bands that cannot be satisfied by answering new questions alone.
5. Determine which unanswered parent traits could satisfy remaining groups.
6. Estimate the additional opportunity created by answering each one.

Give the greatest priority to:

- One unanswered topic away from a potential match.
- Two unanswered topics away.
- Several potential matches involving the same unanswered topic.

Give progressively less priority to distant matches.

We should evaluate actual possible answers against the targeting rules, including exclusivity and overlapping groups, rather than simply counting missing groups.

And critically, **never tell the consumer which answer qualifies them.** Recommend the question, not the commercially desirable answer.

We want truthful information.

## Signal C — Actual available advertising inventory

A live campaign alone isn't necessarily a useful opportunity.

The recommendation engine should also consider:

- Active media runs.
- Applicable bids.
- Remaining campaign availability.
- Media run frequency limits.
- Offers the consumer has already completed.
- Opportunities the consumer already qualifies for.
- Whether newly qualifying would produce a genuinely new opportunity.

Some of these checks already exist in:

`lib/qlarius/jobs/reconcile_offers_for_mefile_worker.ex:75`

This matters because ten campaigns that cannot deliver anything to a particular consumer may be less valuable than one campaign that can.

I would also separately incorporate relevant creator-content audience boosts from `Qlarius.Tiqit.ContentAudiences`, without using recommendations to expose restricted content targeting criteria.

## Signal D — Broad matching demand

Continue to use general campaign demand.

Even when a specific near-match doesn't exist, certain traits may be valuable because they recur frequently across campaigns.

Consider:

- Number of distinct active campaigns.
- Number of distinct sponsors.
- Number of relevant media runs.
- Historical campaign demand.
- Recently introduced demand.

Use diminishing returns so one large sponsor or heavily duplicated campaign cannot dominate the recommendations.

## Signal E — Personal relevance

Recommendations should reflect what we already know about the consumer.

Examples:

- A consumer who has tagged hiking might enjoy answering questions about outdoor recreation.
- Someone who has tagged a dog might find pet care topics relevant.
- Someone who has expressed an interest in travel might enjoy sharing travel preferences.

Sources could include:

- Existing MeFile tags.
- Explicit interests.
- Current Builder session activity.
- Consumer-initiated searches.
- Recent, authorized Qai suggestions.
- Topics the consumer explicitly brings up in chat.

Use these signals to select relevant questions, not to infer and save answers.

## Signal F — Ease of answering

Not all questions require the same effort.

A simple single-select question with four familiar options is much easier than a multi-select topic with eighty options.

Calculate a lightweight effort estimate using:

- Input type.
- Number of available choices.
- Expected number of selections.
- Sensitivity.
- Historical completion rate.
- Historical time to answer.
- Modal abandonment rate.

This becomes particularly important for new consumers.

The first few interactions should feel almost effortless.

## Signal G — Freshness and fatigue

The most valuable question in the system is not necessarily appropriate if the consumer has dismissed it repeatedly.

Reduce priority based on:

- Recent impressions.
- Previous deferrals.
- Repeated modal abandonment.
- Recent prompts in the same category.
- Recently declined Qai suggestions.

Apply hard suppression for explicit opt-outs.

---

# 8. A proposed initial scoring model

I would start with a transparent, deterministic scoring model rather than asking an LLM to rank the catalog.

Each eligible unanswered parent trait receives a score out of 100.

Suggested initial weights:

- **35 points — Personalized matching opportunity**
- **20 points — ESSENTIALS importance**
- **15 points — Active advertising demand**
- **10 points — Personal relevance**
- **10 points — Ease of answering**
- **5 points — Relevant media/content opportunities**
- **5 points — Freshness and discovery**

Then apply fatigue penalties and suppression rules.

These are starting hypotheses, not empirically validated weights.

### Example

Imagine two unanswered topics:

**Pets**

- Not an ESSENTIALS question.
- Four live campaigns are potentially one answer away.
- Easy to answer.
- No previous deferrals.

**Household information**

- An ESSENTIALS question.
- Frequently targeted.
- No immediate near-match opportunities.
- Previously deferred twice.

Pets should probably win the featured position for this consumer.

For another MeFile, the ranking could be completely different.

### Adaptive weighting

I would adjust the scoring emphasis as the MeFile develops.

**New MeFile**
- More ESSENTIALS.
- More easy questions.
- Less dependence on near-match signals, because we know relatively little yet.

**Developing MeFile**
- Balanced ESSENTIALS and personalized matching.
- More related interests.
- More cross-category discovery.

**Mature MeFile**
- Primarily incremental matching opportunities.
- Newly available campaign demand.
- Fresh topics and occasional relevant reviews.

This keeps Builder useful even after the initial onboarding period.

---

# 9. Rank the collection, not just individual questions

Even a perfect individual scoring algorithm could produce a terrible screen.

For example, the four highest-ranked suggestions might all concern automotive ownership.

Instead, I would construct a deliberately varied collection:

- **Featured:** Highest-value eligible recommendation.
- **Alternative 1:** A useful unanswered ESSENTIALS topic.
- **Alternative 2:** A personalized matching opportunity from another category.
- **Alternative 3:** Something easy, interesting, or unexpected.

If the featured recommendation already satisfies one of these roles, use the extra slot for variety.

The initial collection should generally span three or four categories.

After an answer, recalculate recommendations in the background, but keep the other visible cards stable. The consumer shouldn't be trying to tap a card that suddenly moves or disappears.

Reserve a small proportion of suggestions for discovery. Otherwise, commercially popular traits will crowd out everything else and the MeFile will become less expressive.

---

# 10. Better question prompts

I would separate the **trait name**, **survey question**, and **Builder invitation**.

They serve different purposes.

For example:

- Trait name: `Pet Ownership`
- Survey question: `Which of the following pets do you currently own?`
- Builder invitation: **Any pets at home?**

Another:

- Trait name: `Typical Daily Diet`
- Survey question: `Which option best describes your typical daily diet?`
- Builder invitation: **What's usually on your plate?**

Another:

- Trait name: `Travel Intent`
- Survey question: `Where are you planning to travel in the next twelve months?`
- Builder invitation: **Any trips on the horizon?**

The Builder invitation earns the tap. The existing modal asks the precise question.

The current `SurveyQuestion` schema already contains the question text, and the Edit Tag modal renders it. I'd preserve that distinction.

### Suggested additional editorial fields

At the parent-trait level, I would consider adding:

- `builder_prompt` — Short conversational headline.
- `builder_description` — Optional supporting sentence.
- `builder_illustration` — Illustration key.
- `builder_priority` — Editorial importance adjustment.
- `builder_effort` — Optional effort override.
- `builder_enabled` — Whether the topic is eligible for proactive suggestions.

Potentially support multiple approved prompt variants later.

AI could help generate initial copy in the administrative interface, with editorial review before publication. We shouldn't need a live AI call every time a consumer opens Builder.

### Explain why, selectively

A small contextual label could help establish relevance:

- A great place to start
- Part of your ESSENTIALS
- Useful for matching
- Based on your interests
- From your chat with Qai
- Something new to explore

Avoid displaying advertiser identities, exact targeting conditions, or implied financial rewards for specific answers.

---

# 11. Builder and Qai should share one brain

I would make this a core architectural requirement.

Builder and Qai should be two interfaces to the same recommendation system, rather than having separate recommendation logic that gradually diverges.

I would extract and expand the current `Qlarius.Qai.TagPriorities` logic into a shared YouData context, perhaps:

`Qlarius.YouData.TagRecommendations`

It would return ranked recommendation objects containing:

- Parent trait ID.
- Trait name.
- Category.
- Builder invitation.
- Question text.
- Recommendation reason.
- Relative priority.
- Estimated effort.
- ESSENTIALS status.
- Appropriate Builder link.
- Permitted presentation context.

The internal matching data used to calculate the ranking should remain separate from what is given to Qai or exposed to the consumer.

### Builder would use it to:

- Construct the featured recommendation.
- Select alternative cards.
- Shuffle suggestions.
- Explain relevance.
- Refresh recommendations after saves.

### Qai would use it to:

- Decide which question to ask next.
- Follow a topic the consumer has introduced.
- Suggest relevant, high-value unanswered questions.
- Recognize when the consumer has done enough.
- Hand off complicated questions to the Edit Tag modal.

For example:

> **Qai:** I've got a couple of ideas that could help personalize your matches. Want to try one?

> **Consumer:** Sure.

> **Qai:** Any pets at home?

> **Consumer:** Two dogs.

> **Qai:** Want me to add Dog to your Pets tags?

> **Consumer:** Yes.

> **Qai:** Nice! Added. That gives us another way to find relevant sponsorships for you.

Qai already has considerable support for this behavior, including confirmation, topic continuity, policy enforcement, and sign-offs.

The shared engine would make the selection substantially smarter.

## Shared recommendation memory

This is particularly important.

If someone selects **Maybe later** on an automotive question in Builder, Qai shouldn't ask them that same question five minutes later.

Likewise, if they decline a question in Qai, Builder shouldn't immediately feature it.

Both experiences should share recommendation history and suppression preferences, while retaining their own permission and sensitivity rules.

I'd also treat explicit conversational intent as higher priority than the ranking algorithm. If the consumer wants to discuss music, Qai shouldn't interrupt with household information merely because it has a higher score.

---

# 12. Recommendation history and pacing

I would maintain a small recommendation-history record per MeFile and parent trait containing:

- Last presented time.
- Presentation count.
- Last interaction.
- Last presentation channel.
- Deferral count.
- Suppressed-until date.
- Explicit dismissal status.

Illustrative starting rules:

- First **Maybe later**: suppress for 7 days.
- Second **Maybe later**: suppress for 30 days.
- Third **Maybe later**: suppress for 90 days.
- **Not interested**: suppress indefinitely unless restored.
- Modal opened and closed: soft reduction in priority.
- Merely displayed: modest temporary reduction.
- Answered: remove from unanswered recommendations.

The existing saved Skip mechanism and its configured `ripen_days` should continue to operate separately.

Very personal topics should not be proactively promoted through this system. Existing sensitivity notices, Qai policies, and MeCP grant restrictions should take precedence over every ranking score.

I would also allow **Done for now** to pause proactive tag prompts across the experience, including Qai, without preventing the consumer from voluntarily reopening Builder.

---

# 13. Bring Builder outside the Builder

The slow-drip experience shouldn't require consumers to deliberately visit `/me_file_builder` every time.

Once we have a shared recommendation engine and reusable card component, a single suggested question could appear naturally elsewhere.

### Home

An occasional compact recommendation:

> **One quick tag?**
>
> Any pets at home?
>
> **Add tags**　　Later

### Empty Ads experience

Instead of only directing the consumer to the full Builder:

> **Let's look for more matches.**
>
> Here are a couple of topics that could help.

Show two actual, personalized suggestions.

### After collecting sponsorships

Occasionally, when appropriate:

> **Want to improve your future matches?**
>
> Here's one topic you haven't explored yet.

### MeFile

A small personalized invitation alongside the existing Add Tags action.

### Qai

A conversational suggestion when the consumer is already engaged or explicitly asks what they can do next.

Not all of these should appear simultaneously. They should share a common frequency budget.

The existing `Qlarius.Nudges` infrastructure could help coordinate this.

---

# 14. How we should measure success

I would resist optimizing for the number of tags created in a single session.

That metric could encourage exactly the experience we're trying to avoid.

### Primary product metrics

- New, non-skip topics answered per consumer over 30 days.
- Percentage of consumers returning to add tags on multiple days.
- Percentage of Builder visits resulting in at least one new answer.
- Time to first successful tag.
- Incremental eligible sponsorships resulting from tagging.
- Time from signup to first additional match.

### Recommendation quality

- Recommendation impression-to-open rate.
- Modal open-to-save rate.
- Deferral and dismissal rates.
- Completion rate by question and category.
- Matching opportunities realized after answering.
- Performance of recommendation reasons and prompt variants.

### Consumer experience safeguards

- Modal abandonment.
- Repeated question exposure.
- Rapid tag deletion or correction.
- Qai tagging opt-outs.
- Consumer retention.
- Tag quality and consistency.

Ultimately, the measure of success is whether consumers build richer, more accurate MeFiles voluntarily over time and receive more relevant experiences as a result.

---

# 15. Recommended implementation sequence

## Phase 1 — The new Builder experience

Deliver the visual and interaction improvements first.

- Builder / Index selector.
- Featured recommendation plus three alternatives.
- Existing Edit Tag modal integration.
- Conversational question prompts.
- Save confirmations and tag-chip feedback.
- Shuffle, Maybe later, and Done for now.
- Shared recommendation history.
- Initial ranking using existing ESSENTIALS and campaign demand logic.
- Update introductory onboarding links to land in guided Builder where appropriate, while preserving explicit survey links.

## Phase 2 — Personalized matching intelligence

- Near-match scoring using actual target bands.
- Existing anti-trait logic.
- Media run and bid availability.
- Incremental opportunity detection.
- Personalized candidate ranking.
- Relevant creator-content opportunities.
- Real matching feedback.

For performance, precompute and cache shared campaign targeting information, then evaluate it against individual MeFiles. Avoid running the complete offer reconciliation process separately for every possible answer.

## Phase 3 — Qai and contextual discovery

- Shared recommendation service across Builder and Qai.
- Shared deferrals and pacing.
- Context-sensitive follow-up questions.
- Home and empty Ads recommendations.
- Editorial tools for Builder prompts.
- Recommendation analytics.

## Phase 4 — Adaptive optimization

Use actual consumer behavior to improve ranking weights, prompt effectiveness, effort estimates, and pacing.

I would wait for meaningful interaction data before introducing machine learning into the ranking process. The initial deterministic approach will be more explainable, easier to tune, and less expensive.

---

# My overall recommendation

Build **Option C: Spotlight + Personalized Mix**, powered by a shared, personalized recommendation engine.

Make the experience revolve around four principles:

1. **Always offer something worthwhile.** Use actual matching opportunities, ESSENTIALS, and personal relevance.
2. **Always offer a choice.** Never make one question the price of continuing.
3. **Always acknowledge progress.** Make each successful answer feel valuable.
4. **Always make stopping feel good.** The consumer should never feel behind.

The lasting product opportunity is to turn MeFile creation from an onboarding obligation into an enjoyable, recurring part of using Qadabra.

The consumer should leave thinking:

> *That was easy. I added a couple of things about myself, and now Qadabra can do a little more for me.*
