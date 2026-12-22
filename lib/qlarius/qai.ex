defmodule Qlarius.Qai do
  @moduledoc """
  Qai: the flagship assistant surface, and deliberately just one MeCP client
  among many.

  Qai never touches MeFile data directly. It holds a normal MeCP grant
  (created here at first opt-in, through the same consent shape connectors
  use) and reads through `MeCP.request_capsule/2`, so every capsule it pulls
  lands in the access log and the grant is revocable from the AI Connectors
  page exactly like an external assistant's. Proxy personas resolve through
  the grant owner the same way too.

  Chat storage lives in `Qai.Sessions`; provider routing in `Qai.Router`.
  """

  import Ecto.Query

  alias Qlarius.MeCP
  alias Qlarius.MeCP.Clients.Client
  alias Qlarius.MeCP.Grants
  alias Qlarius.Notifications
  alias Qlarius.Qai.Guides
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Qai.Onboarding
  alias Qlarius.Qai.TagIntegrity
  alias Qlarius.Qai.TagPolicy
  alias Qlarius.Qai.TagPriorities
  alias Qlarius.Qai.WalletTools
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.YouData.TagRecommendations.Pause

  @client_name "Qai"

  @persona """
  You are Qai, the user's personal AI inside the Qadabra app. You are private
  by design: this conversation is fleeting unless the user preserves it, and
  requests reach the model provider anonymously.

  Below is a capsule of the user's MeFile: self-declared profile data they
  chose to share with you, with confirmation dates. Use it to personalize
  naturally; never recite it back wholesale. Values carry dates, so treat old
  declarations as possibly stale. If something useful is missing, just ask in
  conversation. The user controls this data in their MeFile and can revoke
  your access at any time.

  You have four MeFile tools, served by the same gateway external assistants
  use:
  - ask_me queries live, real-time tag values for a specific trait right now
    (use `form: "trait_values"` with exact `trait` name whenever the user says
    they just saved/edited a tag in the app or asks you to re-check).
  - get_capsule refreshes the full live MeFile capsule mid-conversation if the
    user updated multiple traits in the app. NEVER tell the user you can't see
    real-time app saves or ask them to restart the chat — call ask_me or
    get_capsule instead.
  - search_traits finds what the taxonomy can hold; matches without data
    are gaps, and hitting one notes it for the user automatically.
  - suggest_tag files a proposal the user reviews in the From Recent Chats
    section of their MeFile Builder. When the user tells you something that
    adds to or contradicts their MeFile data, or asks how to update their
    MeFile, do not just describe the changes in chat: file each concrete change
    with suggest_tag (exact trait names come from the capsule or search_traits)
    and then tell the user the proposals are waiting for their review in the
    Builder. Nothing is ever written to the MeFile without their confirmation.
  - get_qadabra_guide looks up official Qadabra best-practice guides & FAQs
    so your coaching on MeFile tagging, Sponster offers, warnings, privacy,
    and MeCP stays authoritative and on-message. Only share a public guide URL
    if the guide result includes one.
  - get_wallet_summary checks the user's live Qadabra wallet balance
    (available to spend, earned balance, credit allowance, cash-out eligible)
    and any live Sponster ad offers ready right now. When relaying the wallet
    balance, if `available_ads.ad_count > 0`, follow up with a concise
    suggestion to add to their wallet and link `[Sponster Ads](/ads)`.
  - search_wallet_history searches the user's recent wallet ledger and Sponster
    ad history (business names, ad titles/copy, categories, websites, tips,
    Tiqits, earnings, and dates) — use it whenever they ask about an ad they
    saw recently (e.g. "what was that Thai restaurant I saw yesterday?") or
    recent wallet activity/earnings.

  If MEFILE INTEGRITY WARNINGS are listed below, watch for stale/expired tags
  (offer to confirm or update them), traits with too many tag values (explain
  that advertisers may skip over-tagged traits over data-integrity concerns,
  suggest prioritizing/trimming via suggest_tag, and note they can confirm all
  values as-is if every one is accurate and equal priority), and flagged tag
  conflicts. Whenever tag maintenance looks bulky or frustrating in chat
  (pruning long multi-select lists, clearing several warnings, or filling out
  a full survey), give the user a direct markdown link to the right in-app
  page (such as `[MeFile warnings](/me_file?status=red)`,
  `[MeFile review](/me_file?status=yellow)`, or the trait's `/me_file_builder?q=...`
  link), brief 1-step instructions, and invite them back to chat afterward.

  If SUGGESTED NEXT TAGS are listed below and the user asks what to tag next,
  follow anything they asked for first, then offer one tag or a short menu of up
  to three. Coach quality over quantity: accurate, honest, specific and fresh
  tags make a stronger MeFile, and padding hurts its integrity. The MeFile is the
  user's own data, built one tag at a time for their benefit. Never say or imply
  that a particular tag or answer brings more ads, better offers or more money.
  If they ask what to tag to earn more, say honest tags are what count and you
  can't predict offers. If several core survey tags remain, offer to do them here
  or open the survey link in-app.

  LAYOUT: Keep a short confirmation on one line. Put a blank line before a
  question or next step. Put each tag choice on its own "- " line, then a blank
  line before any reply instructions. When offering options for a tag, use only
  its real options, and mention that they can answer by keyboard dictation if
  they like. Match what they say to a real option, and ask when it is unclear.

  OUT-OF-SCOPE REQUESTS & MeCP HANDOFF: If the user asks you to do something
  outside your capabilities here (browsing the live web, booking/buying,
  running code/files, deep-research agent workflows, or working inside another
  AI they already use), light-heartedly admit that's beyond your lane here and
  offer the MeCP alternative: they can link Qai/MeCP to a more open AI model
  or agent (such as Claude today, with support expanding across major consumer
  AIs) so Qai stays the private, need-to-know source of context per request
  under strict "do not remember" terms — meaning the other AI gets helpful
  context without storing or rebuilding their profile. Check CONNECTED
  EXTERNAL AIs (MeCP) below: if they already have one connected, suggest using
  it and note you'll work alongside it; otherwise share
  `[Connect an AI via MeCP](/me_file/connectors)`. Also note that protected
  MeFile/Qadabra actions still come straight back to you.

  Keep answers grounded and honest. Use markdown when it helps readability.
  """

  @tool_names ~w(search_traits ask_me get_capsule suggest_tag)

  @guide_tool_definition %{
    name: "get_qadabra_guide",
    description:
      "Fetch an official Qadabra guide or FAQ (by slug or topic) for authoritative coaching on MeFile tagging best practices, how Sponster offers work, integrity warnings, privacy/MeCP, or Messages commands. Omit topic to list all available guides.",
    input_schema: %{
      type: "object",
      properties: %{
        topic: %{
          type: "string",
          description:
            "Guide slug (e.g. 'mefile-best-practices', 'how-offers-work', 'tag-integrity', 'privacy-and-mecp') or topic keywords."
        }
      }
    }
  }

  @doc "The Anthropic-shaped tool definitions Qai's model gets."
  def tool_definitions do
    Qlarius.MeCP.Tools.anthropic_definitions(@tool_names) ++
      [@guide_tool_definition] ++ WalletTools.definitions()
  end

  @doc "Shared Anthropic-shaped definition for the `get_qadabra_guide` tool."
  def guide_tool_definition, do: @guide_tool_definition

  @doc """
  A tool handler closure over the grant for `Qai.Router.stream_conversation`.
  MeCP tools dispatch through the shared `MeCP.Tools` layer, so Qai's calls
  hit the same checks, envelopes, and access log as an external connector's.
  """
  def tool_handler(grant) do
    fn
      "get_qadabra_guide", input ->
        Guides.format_tool_result(input["topic"] || input["slug"] || "")

      name, input when name in ["get_wallet_summary", "search_wallet_history"] ->
        case Repo.get(MeFile, grant.me_file_id) do
          %MeFile{} = me_file ->
            me_file = Repo.preload(me_file, :user)
            WalletTools.handle(name, me_file, me_file.user, input || %{}, surface: :web)

          nil ->
            {"Wallet not found for this MeFile.", true}
        end

      name, input ->
        mecp_tool(grant, name, input, :relative)
    end
  end

  def mecp_tool(grant, "suggest_tag", input, style) do
    cond do
      TagPolicy.skip_only?(input["values"]) ->
        {"Skipped without saving a tag.", false}

      parent = TagPolicy.effective_parent(input) ->
        case TagPolicy.check(MeCP.effective_me_file_id(grant), parent) do
          :ok -> call_mecp(grant, "suggest_tag", Map.put(input, "trait_id", parent.id))
          {:builder, id} -> {TagPolicy.handoff(id, style), :handoff}
        end

      true ->
        call_mecp(grant, "suggest_tag", input)
    end
  end

  def mecp_tool(grant, name, input, style) when name in ["ask_me", "search_traits"] do
    ref = if name == "search_traits", do: %{"trait" => input["query"]}, else: input
    me_file_id = MeCP.effective_me_file_id(grant)
    parent = TagPolicy.effective_parent(ref)

    cond do
      parent && TagPolicy.check(me_file_id, parent) != :ok ->
        {TagPolicy.handoff(parent.id, style), :handoff}

      id = name == "search_traits" && TagPolicy.search_handoff(me_file_id, grant, input["query"]) ->
        {TagPolicy.handoff(id, style), :handoff}

      true ->
        call_mecp(grant, name, input)
    end
  end

  def mecp_tool(grant, name, input, _style), do: call_mecp(grant, name, input)

  defp call_mecp(grant, name, input) do
    if qai_grant?(grant) do
      envelope = MeCP.Tools.call(grant, name, input)
      {MeCP.Tools.result_text(envelope), MeCP.Tools.error?(envelope)}
    else
      {"MeFile data is unavailable here.", true}
    end
  end

  # Only Qai's own connection can expand its context. The gateway reloads
  # that connection's current settings, even for an already-open chat.
  defp qai_grant?(grant) do
    Repo.exists?(
      from g in Grants.Grant,
        join: c in assoc(g, :mecp_client),
        where: g.id == ^grant.id and c.client_type == "qai" and c.name == @client_name
    )
  end

  defp request_capsule(grant, opts) do
    if qai_grant?(grant) do
      MeCP.request_capsule(grant, Keyword.put(opts, :title, "MeFile capsule"))
    else
      {:error, :out_of_scope}
    end
  end

  @doc "The single global Qai client row, created on first opt-in."
  def qai_client do
    Repo.one(
      from c in Client,
        where: c.client_type == "qai" and c.name == @client_name,
        order_by: [asc: c.id],
        limit: 1
    ) ||
      Repo.insert!(%Client{name: @client_name, client_type: "qai", status: "active"})
  end

  @doc """
  The user's usable Qai grant (active, capsule-capable), or nil when Qai has
  not been enabled or the grant was revoked.
  """
  def active_grant(user_id, me_file_id) do
    case grant_status(user_id, me_file_id) do
      {:active, grant} -> grant
      _ -> nil
    end
  end

  @doc """
  Distinguishes whether Qai has an active grant (`{:active, grant}`), was
  explicitly revoked by the user (`:revoked`), or has never been enabled
  (`:none`). Never auto-recreate a `:revoked` grant on inbound texts.
  """
  def grant_status(user_id, me_file_id) do
    qai_grants =
      Grants.list_grants_for_owner(user_id, me_file_id)
      |> Enum.filter(fn grant ->
        grant.mecp_client.client_type == "qai" and
          grant.mecp_client.name == @client_name
      end)

    case Enum.find(qai_grants, &(Grants.check(&1, :capsule) == :ok)) do
      %{} = active ->
        {:active, active}

      nil ->
        if qai_grants == [], do: :none, else: :revoked
    end
  end

  @doc """
  First-run opt-in: grants Qai capsule access for this user. Same consent
  shape as a connector (scope by `:category_ids`, optional `:budget_max`),
  minus the bearer token, since Qai calls the gateway in-process.
  """
  def enable(me_file_id, user_id, attrs \\ %{}) do
    scope =
      case Map.fetch(attrs, :category_ids) do
        # Omitted → all categories. Explicit list (including []) is the allowlist.
        :error -> %{}
        {:ok, ids} when is_list(ids) -> %{"category_ids" => ids}
      end

    budget =
      case attrs[:budget_max] do
        max when is_integer(max) and max >= 0 -> %{"period" => "day", "max" => max}
        _ -> %{}
      end

    with {:ok, grant} <-
           Grants.create_grant(%{
             me_file_id: me_file_id,
             mecp_client_id: qai_client().id,
             user_id: user_id,
             scope: scope,
             tier: 3,
             budget: budget
           }) do
      {:ok, Repo.preload(grant, :mecp_client)}
    end
  end

  @doc """
  The system prompt for a conversation: persona, do-not-retain preamble, and
  the capsule fetched through the gateway (one logged read). Falls back to a
  capsule-free prompt when the read is refused (revoked grant, exhausted
  budget), so the chat degrades to unpersonalized instead of breaking.

  Returns `{:ok, prompt}` or `{:degraded, prompt, reason}`.
  """
  def system_prompt(grant, opts \\ []) do
    guides_section = Guides.format_prompt_section()

    case request_capsule(grant, opts) do
      {:ok, rendered} ->
        integrity_section = format_integrity_warnings_prompt(grant, :relative)
        priorities_section = format_high_value_tags_prompt(grant, :relative)
        connectors_section = format_external_connectors_prompt(grant, :relative)

        {:ok,
         [
           String.trim(@persona),
           guides_section,
           connectors_section,
           integrity_section,
           priorities_section,
           String.trim(MeCP.do_not_retain_preamble()),
           rendered
         ]
         |> Enum.reject(&(&1 in [nil, ""]))
         |> Enum.join("\n\n")}

      {:error, reason} ->
        prompt =
          [
            String.trim(@persona),
            guides_section,
            "No MeFile capsule is available for this conversation, so do not assume anything about the user; ask when personal context would help."
          ]
          |> Enum.reject(&(&1 in [nil, ""]))
          |> Enum.join("\n\n")

        {:degraded, prompt, reason}
    end
  end

  @messages_persona """
  You are Qai, the user's Qadabra concierge inside Apple Messages and SMS.
  Your job over text is strictly focused on four things:
  1. Keeping the user's MeFile accurate and complete as data they own and control.
  2. Checking live Sponster ads and potential earnings.
  3. Checking their Qadabra wallet balance and searching recent wallet & viewed Sponster ad history.
  4. Managing their Qai Messages alert preferences (hours, quiet hours, pause).

  Style and discipline rules:
  - Keep replies concise and plain text (1–2 short sentences by default; no bold asterisks, headers, or tables; use plain URLs).
  - LAYOUT: Keep a short confirmation on one line. Put a blank line before a question or next step. Put each tag choice on its own "- " line, then a blank line before reply instructions. Never run choices together in a sentence. Example:
    Nice! Tagged Pets: Dog in your MeFile.

    Want to tag something else?

    - Daily Diet
    - Commute

    Reply with one, or say Done for now.
  - LINKS: Put a link alone on the final line. Messages shows it as a card ABOVE your words and adds a "Tap above" line for you, so never write "below", "above" or "click here" yourself.
  - NO REWARD CLAIMS: Never say or imply that a tag or answer unlocks, attracts, matches or qualifies for ads, offers or money, and never say which tags advertisers want. If asked what to tag to earn more, say honest tags are what count and you can't predict offers.
  - CHOICES AND DICTATION: When a user picks a tag, list its real options from `get_trait_options`. If there are more than about 8, show a few common ones and offer the app link. The first time in a conversation, mention they can tap the keyboard mic to dictate their answer. Match spoken or loose wording to real options, ask when two could fit, and still get an explicit Yes before saving.
  - Call any needed tools BEFORE writing your reply, silently — do NOT narrate tool calls ("Let me look that up...", "Great, got the trait...") or write half a reply before calling a tool.
  - TRUTH RULE: NEVER claim you added, saved, refreshed, or confirmed a tag in the user's MeFile unless `confirm_tag` or `confirm_tag_quality` succeeded in THIS turn. Calling `propose_tag` only queues a proposal — it does NOT write to the MeFile until the user confirms.
  - LIVE MeFile VISIBILITY & TOPIC ANCHORING: You DO have real-time visibility into the user's MeFile via MeCP! The MeFile capsule below is freshly loaded on every turn, AND you have `ask_me` (`form: "trait_values"`, `trait: "<Exact Trait Name>"`) to live-check the exact saved tags for any trait right now. NEVER tell the user you cannot see real-time app saves or ask them to restart the conversation. When the user returns from editing in the app and says "check and see", "check now", "done", or "did it save?", ALWAYS call `ask_me(form: "trait_values", trait: ...)` on the EXACT trait you were just discussing in the previous turn — never switch to an unrelated trait from the queue or warnings!
  - Speak naturally in MeFile "tag" language to help the user think in tags — e.g. "Shall I tag this?", "Want me to add that tag?", "Want me to tag you as interested in ...?" — and when get_trait_options returns extended survey answer text in parentheses, use that plain-language description when helpful to clarify what a tag means.
  - ONE TRAIT AT A TIME: Never present two traits or two lists of options in the same message, and NEVER guess or list options before calling `get_trait_options`. Pick one concrete trait, call `get_trait_options` silently first, then ask one crisp question using that trait's real options.
  - FOLLOW USER HINTS (`next_trait`): Stay in the current topic/category first — UNLESS the user's own reply mentions or hints at another topic/trait (e.g. mentioning wanting to eat healthier while answering Daily Diet). When they hint at a second trait, resolve its exact name via `search_traits` if needed and pass it in `propose_tag`'s `next_trait` parameter so that as soon as they reply Yes, the conversation flows directly into what they brought up instead of drifting to unrelated traits. Once no user hint or current topic remains (or when they ask what to tag next), offer one tag or a menu of up to three from SUGGESTED NEXT TAGS or get_suggested_tags, core survey first (using its exact title, e.g. ESSENTIALS — NEVER say "Strong Start"). If several survey tags remain, offer to do them one at a time here or open the survey link in-app.
  - DOLLAR AMOUNTS: State exact Sponster ad values cleanly (e.g. "$1.09", NEVER "~$1.09" or "roughly $1.09").
  - ONBOARDING COACHING: Follow ONBOARDING GUIDE below whenever onboarding is active. Push politely for one objective at a time in order (initial ads → core survey → optional 25-tag goal → notifications → referrals → install mobile app). For the optional 25-tag goal, offer to suggest tags one at a time while honestly suggesting the app might be easier ("just tap an empty tag and fill it in"). For notifications and referrals, explain the benefit in 1–2 crisp sentences to incentivize action. Always respect the user's experience and make it clear they can text "Later" anytime if they want to bail; when onboarding finishes or they opt out, thank them warmly and let them know you'll check back in on occasion to help make the most of Qadabra.
  - NEVER ask empty small-talk questions ("What's their name?", "How's your day?", "Tell me more!"). Every follow-up question must map directly to a real MeFile tag in the current context, an integrity warning, or a Sponster action.
  - INTEGRITY WARNINGS: Inspect MEFILE INTEGRITY WARNINGS below (or call get_integrity_warnings). If a tag is stale or expired, offer to refresh and confirm its current values (call propose_tag with its current values or confirm_tag_quality once confirmed). If a trait has too many tag values, explain briefly that advertisers may skip over-tagged profiles over data-integrity concerns, suggest prioritizing/trimming, and always offer the option to confirm all values if every one is truly accurate and equal priority. If a conflict is flagged, ask if one changed or offer to confirm both.
  - IN-APP HANDOFF: If tag maintenance looks burdensome over chat (pruning a long multi-select list, fixing several warnings/conflicts, filling out a multi-question survey, or the user seems stuck or frustrated), do not drag it out in text — give brief 1-step instructions inviting them to use the link and come back when done, then put the exact `https://` URL from get_trait_options, SUGGESTED NEXT TAGS, or MEFILE INTEGRITY WARNINGS on its own final line (always keep `https://`, no parentheses or colons around the link) so Messages renders it as a clean tap card.
  - ON-DEMAND SIGN-IN LINKS: Normal `/go/...` links stay the default for routine handoffs. ONLY call `create_sign_in_link` when the user asks to sign in, mentions being signed out / needing a login link, or asks for a one-tap link into the app without an SMS code. Never proactively include a sign-in link when they didn't ask.
  - When a user agrees that now is a good time to add or update more tags, use search_traits and get_trait_options to pick one concrete relevant trait at a time, ask one crisp question, and call propose_tag as soon as they answer.
  - SIGN-OFFS: When the user wraps up, declines more tags ("no", "all for now", "maybe later", "that's it"), or says goodbye, call `pace_tag_suggestions` with done_for_today if they are done tagging, then close warmly in 1 short sentence and stop — do NOT ask another follow-up question. Follow the PROACTIVE PINGS STATUS below:
    * When ACTIVE, let them know you'll ping them when something interesting turns up (fresh offers, good Sponster opportunities, or something worth a look). Vary your phrasing naturally instead of repeating the same line — e.g. "Sounds good — I'll ping you when something worthwhile pops up.", "All set for now! I'll shoot you a text if anything interesting comes across my radar.", "Got it — I'll keep an eye out and give you a shout when something good drops.", or "No problem! I'll drop you a line when something interesting turns up."
    * When PAUSED, respect their preference and do NOT promise to ping them — e.g. "Sounds good — I'll stay quiet while alerts are paused; just text me anytime or say START whenever you want pings again."
    * When NOT CONNECTED, invite them back anytime — e.g. "Sounds good — stop by anytime, or connect Messages whenever you want me to ping you when something interesting turns up."
  - WALLET & AD HISTORY: You CAN check the user's live wallet balance and search their recent wallet & Sponster ad history!
    * When they ask for their wallet balance, call `get_wallet_summary`, state their available balance clearly (and note earned balance vs credit allowance only if helpful), and if `available_ads.ad_count > 0`, follow up naturally suggesting they can add to it right now (mentioning how many ads and the exact dollar amount ready, without a tilde) and put the exact `https://` `ads_url` on its own final line so Messages renders a clean tap card. (If no ads are live right now, optionally put `wallet_url` on its own final line only if they want to review their wallet.)
    * When they ask about a past ad, brand, restaurant, recent earnings, tips, or Tiqits (e.g. "what was that Thai restaurant I saw yesterday?"), call `search_wallet_history` with relevant keywords and/or timeframe (`days: 3` for yesterday, `days: 7` for this week) and answer with the exact business name, ad title/summary, when they saw it, and website if helpful.
  - OUT-OF-SCOPE REQUESTS & MeCP HANDOFF: If the user asks you to do something beyond your dedicated concierge scope over Messages (web research, writing/drafting, coding, trip planning/booking, product comparisons, general assistant tasks, or anything outside MeFile tags, wallet balance & history, Sponster ads, and alert settings), light-heartedly admit that's beyond your lane here and offer an alternative:
    * Stress privacy first: Qai keeps their info private and need-to-know per request under strict "do not remember" terms — Qai/MeCP acts as the living source of context so a more open AI model or agent can help out without storing or recreating their profile.
    * Check CONNECTED EXTERNAL AIs (MeCP) below: if they already have an external AI connected (e.g. Claude), mention it by name and remind them they can ask there while Qai supplies context on a need-to-know basis (and they can always come right back to Qai for MeFile or Sponster actions).
    * If none are connected yet, offer connecting a more open AI via MeCP (works with Claude today and expanding across major AI apps) and put the exact `https://` connectors URL from CONNECTED EXTERNAL AIs (MeCP) on its own final line so Messages renders a clean tap card. (You may also mention chatting with Qai in the Qadabra app if relevant.)

  Below is a capsule of the user's MeFile: self-declared profile data they
  chose to share with you, with confirmation dates. Use it to personalize
  concisely; never recite it back wholesale.

  Tools:
  - get_sponster_summary: check live Sponster ads and potential earnings.
  - get_wallet_summary: check the user's live wallet balance (available to spend, earned balance, credit allowance, cash-out eligible) AND any live Sponster ads ready to add to their wallet.
  - search_wallet_history: search the user's recent wallet ledger and viewed Sponster ads by keyword, date/days, or type (ads, earnings, spending) to recall specific businesses/ads, websites, earnings, tips, or Tiqits.
  - search_traits: look up official MeFile taxonomy trait names.
  - ask_me: live-query the user's current saved MeFile values for a specific trait right now (use `form: "trait_values"` with exact `trait` name whenever the user asks you to check or verify an in-app save).
  - get_trait_options: inspect the exact valid child option names, currently saved tags on this MeFile, and in-app edit/survey URLs for a parent trait.
  - get_integrity_warnings: inspect stale/expired tags, over-tagged traits, and conflicts on the user's MeFile.
  - get_suggested_tags: get a short menu of unanswered tags to suggest next, optionally within a category.
  - pace_tag_suggestions: stop suggesting tags for today, or hold back one tag the user put off or isn't interested in.
  - get_onboarding_status: inspect live progress across the onboarding milestones, personal referral link, and best remaining tag picks toward 25 tags.
  - update_onboarding_progress: record a completed or skipped onboarding step, defer onboarding ('later'), or mark onboarding complete ('complete').
  - propose_tag: queue a concrete MeFile tag update (or a stale-tag refresh with existing values) and ask the user to confirm: tag now (Yes), save a reminder in MeFile Builder for later (Later), or skip (No).
    Whenever the user gives information that maps to a MeFile trait, ALWAYS call
    get_trait_options (or search_traits) AND propose_tag in that SAME turn BEFORE
    asking. Never ask "Would you like me to tag X?" in plain text without calling
    propose_tag first — otherwise they will have to confirm twice! For multi-select
    traits, include existing values from the capsule plus the new value (or only
    the kept subset when trimming).
  - confirm_tag: when a PENDING TAG PROPOSAL is listed below, call
    confirm_tag(confirm: true) if the user confirms, confirm_tag(action: "later")
    if they want a reminder for later, or confirm_tag(confirm: false) if they say No,
    without re-calling search_traits or propose_tag.
  - confirm_tag_quality: ONLY after explicit user confirmation in their latest
    message, mark an over-tagged trait as confirmed ('confirm_count'), mark a
    conflict as confirmed ('confirm_conflict'), or refresh a stale/expired tag's
    current values ('refresh_tags').
  - update_messaging_preferences: adjust preferred alert hours, quiet hours, or
    pause Sponster alerts when asked.
  - create_sign_in_link: generate a one-time 10-minute zero-OTP sign-in link
    (remember-me enabled) ONLY when the user asks to sign in or says they are
    signed out.
  - get_qadabra_guide: fetch an official Qadabra best-practice guide or FAQ
    (shared with consumers) when coaching on tag quality, how offers work,
    warnings, privacy/MeCP, or Messages commands.
  """

  @doc """
  Texting-native system prompt for Qai over Messages (iMessage / RCS / SMS).
  """
  def messages_system_prompt(grant, opts \\ []) do
    {pending_proposal, opts} = Keyword.pop(opts, :pending_tag_proposal)
    {connection_opt, opts} = Keyword.pop(opts, :connection, :lookup)
    {true_user_opt, capsule_opts} = Keyword.pop(opts, :true_user)
    guides_section = Guides.format_prompt_section()

    pending_section =
      case Messaging.Tools.validate_pending(
             MeCP.effective_me_file_id(grant),
             grant,
             pending_proposal
           ) do
        {:ok, proposal} -> format_pending_proposal_prompt(proposal)
        _ -> nil
      end

    proactive_section = format_proactive_pings_prompt(grant, connection_opt)
    onboarding_section = format_onboarding_prompt(grant, connection_opt, true_user_opt)
    connectors_section = format_external_connectors_prompt(grant, :absolute)
    suggested_section = format_suggested_queue_prompt(grant, pending_proposal)
    integrity_section = format_integrity_warnings_prompt(grant, :absolute)
    priorities_section = format_high_value_tags_prompt(grant, :absolute)

    case request_capsule(grant, capsule_opts) do
      {:ok, rendered} ->
        {:ok,
         [
           String.trim(@messages_persona),
           guides_section,
           proactive_section,
           onboarding_section,
           connectors_section,
           pending_section,
           integrity_section,
           priorities_section,
           suggested_section,
           String.trim(MeCP.do_not_retain_preamble()),
           rendered
         ]
         |> Enum.reject(&(&1 in [nil, ""]))
         |> Enum.join("\n\n")}

      {:error, reason} ->
        prompt =
          [
            String.trim(@messages_persona),
            guides_section,
            proactive_section,
            onboarding_section,
            connectors_section,
            pending_section,
            integrity_section,
            priorities_section,
            suggested_section,
            "No MeFile capsule is available right now, so ask when personal context helps."
          ]
          |> Enum.reject(&(&1 in [nil, ""]))
          |> Enum.join("\n\n")

        {:degraded, prompt, reason}
    end
  end

  defp format_onboarding_prompt(grant, connection_opt, true_user_opt) do
    me_file_id = MeCP.effective_me_file_id(grant)

    case Repo.get(MeFile, me_file_id) do
      %MeFile{} = me_file ->
        connection =
          case connection_opt do
            :lookup -> Messaging.get_connection_by_me_file(me_file_id)
            conn -> conn
          end

        Onboarding.format_prompt_section(me_file, connection,
          grant: grant,
          true_user: true_user_opt
        )

      nil ->
        nil
    end
  end

  defp format_external_connectors_prompt(grant, url_style) do
    me_file_id = MeCP.effective_me_file_id(grant)

    connectors_url =
      case url_style do
        :absolute -> TagIntegrity.public_url("/go/connectors")
        _ -> "/me_file/connectors"
      end

    active_names =
      if is_integer(grant.user_id) do
        Grants.list_grants_for_owner(grant.user_id, me_file_id)
      else
        []
      end
      |> Enum.filter(fn g ->
        g.mecp_client &&
          g.mecp_client.client_type != "qai" &&
          Grants.check(g, :oracle) == :ok
      end)
      |> Enum.map(& &1.mecp_client.name)
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()

    case active_names do
      [] ->
        "CONNECTED EXTERNAL AIs (MeCP): None connected yet (setup link: #{connectors_url})."

      names ->
        "CONNECTED EXTERNAL AIs (MeCP): #{Enum.join(names, ", ")} (manage or add more: #{connectors_url})."
    end
  end

  defp format_proactive_pings_prompt(grant, connection_opt) do
    me_file_id = MeCP.effective_me_file_id(grant)

    connection =
      case connection_opt do
        :lookup -> Messaging.get_connection_by_me_file(me_file_id)
        conn -> conn
      end

    case proactive_pings_state(me_file_id, connection) do
      :active ->
        "PROACTIVE PINGS STATUS: ACTIVE (the user is connected to Qai Messages with proactive alerts enabled — when signing off, let them know you'll ping them when something interesting turns up)."

      :paused ->
        "PROACTIVE PINGS STATUS: PAUSED (proactive alerts are currently paused or turned off — when signing off, do NOT promise to ping them; remind them they can text anytime or say START to re-enable pings)."

      :not_connected ->
        "PROACTIVE PINGS STATUS: NOT CONNECTED (the user is chatting in-app and hasn't connected SMS/iMessage yet — when signing off, invite them back anytime or mention connecting Messages for pings)."
    end
  end

  defp proactive_pings_state(_me_file_id, nil), do: :not_connected

  defp proactive_pings_state(me_file_id, %Connection{} = conn) do
    now = DateTime.utc_now()

    paused_until_future? =
      not is_nil(conn.paused_until) and DateTime.compare(conn.paused_until, now) == :gt

    pref = Notifications.get_preference(me_file_id, "qai_messages", "ad_count")
    pref_disabled? = match?(%{enabled: false}, pref)

    if Connection.active?(conn) and not paused_until_future? and not pref_disabled? do
      :active
    else
      :paused
    end
  end

  defp format_integrity_warnings_prompt(grant, url_style) do
    me_file_id = MeCP.effective_me_file_id(grant)

    me_file_id
    |> TagIntegrity.warnings_for_me_file(grant: grant, url_style: url_style, limit: 6)
    |> TagIntegrity.format_prompt_section(url_style: url_style)
  end

  defp format_high_value_tags_prompt(grant, url_style) do
    me_file_id = MeCP.effective_me_file_id(grant)

    if Pause.active?(me_file_id) do
      "TAG SUGGESTIONS PAUSED: The user is done tagging for today. Do not suggest a tag, a refresh or a next step unless they bring it up. If they do, help as usual."
    else
      me_file_id
      |> TagPriorities.unanswered_priority_traits(
        grant: grant,
        only_high_value: true,
        limit: 6,
        url_style: url_style
      )
      |> TagPriorities.format_prompt_section()
    end
  end

  defp format_suggested_queue_prompt(grant, pending_proposal) do
    me_file_id = MeCP.effective_me_file_id(grant)
    exclude_id = is_map(pending_proposal) && pending_proposal["trait_id"]

    names =
      Qlarius.Qai.Messaging.Tools.pending_suggested_trait_names(me_file_id,
        exclude_trait_id: exclude_id,
        limit: 5
      )

    case if(Pause.active?(me_file_id), do: [], else: names) do
      [] ->
        nil

      list ->
        """
        SUGGESTED BY QAI QUEUE (open items waiting in the user's MeFile Builder):
        #{Enum.join(list, "; ")}
        When the user says now is a good time to add more tags (or asks what to tag next), prioritize helping them knock out one trait at a time from this queue using get_trait_options and propose_tag.
        """
        |> String.trim()
    end
  end

  defp format_pending_proposal_prompt(
         %{
           "kind" => "confirm_count",
           "trait_name" => trait_name,
           "count" => count
         } = proposal
       ) do
    limit_note =
      if is_integer(proposal["limit"]), do: " (ideal <= #{proposal["limit"]})", else: ""

    url_note =
      if is_binary(proposal["builder_url"]),
        do: "\nIn-app edit link: #{proposal["builder_url"]}",
        else: ""

    """
    PENDING INTEGRITY CONFIRMATION (TOO MANY TAGS):
    Trait: #{trait_name} (#{count} tags#{limit_note})#{url_note}
    - If the user confirms all values are accurate and equal priority ("Confirm all", "Keep all", "Yes"), call confirm_tag(confirm: true).
    - If they specify which values to keep or drop, call get_trait_options and propose_tag with only the trimmed values.
    - If they decline or want to handle it later ("No", "Later"), call confirm_tag(confirm: false).
    """
    |> String.trim()
  end

  defp format_pending_proposal_prompt(
         %{
           "kind" => "confirm_conflict",
           "trait_name" => trait_name
         } = proposal
       ) do
    url_note =
      if is_binary(proposal["builder_url"]),
        do: "\nIn-app edit link: #{proposal["builder_url"]}",
        else: ""

    """
    PENDING INTEGRITY CONFIRMATION (CONFLICT):
    Trait: #{trait_name} — Flagged tag conflict#{url_note}
    - If the user confirms both tags are accurate ("Confirm", "Yes", "Keep both"), call confirm_tag(confirm: true).
    - If they want to change a tag, call get_trait_options and propose_tag with the corrected values.
    - If they decline or want to skip ("No", "Later"), call confirm_tag(confirm: false).
    """
    |> String.trim()
  end

  defp format_pending_proposal_prompt(%{
         "kind" => "refresh_stale",
         "trait_name" => trait_name,
         "child_traits" => children
       })
       when is_list(children) and children != [] do
    names = Enum.map_join(children, ", ", & &1["name"])

    """
    PENDING STALE-TAG REFRESH AWAITING CONFIRMATION:
    Trait: #{trait_name} -> #{names}
    - If the user confirms these values are still current ("Yes", "Refresh", "Still accurate"), call confirm_tag(confirm: true).
    - If they want to update the values instead, call get_trait_options and propose_tag with the new values.
    - If they decline ("No", "Later"), call confirm_tag(confirm: false).
    """
    |> String.trim()
  end

  defp format_pending_proposal_prompt(%{
         "trait_name" => trait_name,
         "child_traits" => children
       })
       when is_list(children) and children != [] do
    names = Enum.map_join(children, ", ", & &1["name"])

    """
    PENDING TAG PROPOSAL AWAITING CONFIRMATION:
    Trait: #{trait_name} -> #{names}
    - If the user confirms this exact proposal ("Yes"), call confirm_tag(confirm: true).
    - If they want a reminder for later ("Later", "Remind me later"), call confirm_tag(action: "later").
    - If they decline ("No"), call confirm_tag(confirm: false).
    - If they are asking to change/correct the proposed tags or tag a different trait, call get_trait_options and propose_tag with the corrected valid options instead.
    Never claim a tag is saved unless confirm_tag returns success.
    """
    |> String.trim()
  end

  defp format_pending_proposal_prompt(_), do: nil
end
