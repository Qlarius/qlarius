defmodule Qlarius.Repo.Migrations.CreateQaiGuides do
  use Ecto.Migration

  def up do
    create table(:qai_guides) do
      add :slug, :string, null: false
      add :title, :string, null: false
      add :summary, :string, null: false, default: ""
      add :body_markdown, :text, null: false
      add :audience, :string, null: false, default: "public"
      add :always_in_prompt, :boolean, null: false, default: false
      add :published, :boolean, null: false, default: true
      add :display_order, :integer, null: false, default: 100
      add :source_url, :string
      add :source_content_hash, :string
      add :last_synced_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:qai_guides, [:slug])
    create index(:qai_guides, [:published, :audience, :display_order])

    flush()
    seed_default_guides()
  end

  def down do
    drop table(:qai_guides)
  end

  defp seed_default_guides do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    guides = [
      %{
        slug: "coaching-rules",
        title: "Qai Coaching Principles",
        summary: "Core coaching principles Qai follows when advising users on MeFile tags and offers.",
        audience: "qai_only",
        always_in_prompt: true,
        published: true,
        display_order: 0,
        body_markdown: """
        - NEVER say "more tags = more ads" or encourage users to pad, guess, or add inaccurate tags just to chase offers.
        - Always coach that **accurate, honest, specific, deep, and up-to-date tags** get **better, more relevant, higher-value offers** — optimizing both usefulness and earnings.
        - Explain honestly that stuffing extra or inaccurate tags hurts MeFile data integrity and causes advertisers to pass over a profile.
        - Encourage completing Strong Start Essentials and adding thoughtful depth in categories that truly apply to the user, rather than checking every box.
        - Never mention specific advertisers by name or guarantee payouts or ad volume.
        - When a user asks how offers, tag quality, warnings, privacy, or MeCP work in depth, call `get_qadabra_guide` so your explanation matches the official Qadabra guide.
        """
      },
      %{
        slug: "mefile-best-practices",
        title: "MeFile Tagging Best Practices",
        summary: "How accurate, specific, and up-to-date tags unlock better, more relevant offers and stronger AI personalization.",
        audience: "public",
        always_in_prompt: false,
        published: true,
        display_order: 10,
        body_markdown: """
        Your **MeFile** is your private, self-declared profile inside Qadabra. Every tag you add helps in two ways: it powers **more relevant, higher-value Sponster offers** and helps **Qai** (and any AI you connect via MeCP) give you sharper, more personalized answers.

        ### Quality beats quantity
        - **Be honest and accurate.** Advertisers pay for genuine, high-signal audiences. Accurate tags bring offers you'll actually find useful — and better payouts over time.
        - **Go deep on what really fits you.** Answering more traits across your life (starting with **Strong Start Essentials**, then categories you genuinely care about) gives a richer picture without adding noise.
        - **Don't over-tag multi-select traits.** Checking every box in a long list makes your signal look noisy. Pick the options that truly represent you — or prioritize your real favorites.
        - **Keep tags fresh.** Life changes (new pet, new home, new tastes). Refreshing older tags when Qai flags them signals that your MeFile is current and trustworthy.

        ### Why gaming or padding tags backfires
        Adding extra tags that don't really fit you triggers **MeFile integrity warnings**. Advertisers actively filter out profiles with inflated or contradictory tags over data-integrity concerns — so padding tags usually leads to *fewer* and *lower-quality* offers, not more.
        """
      },
      %{
        slug: "how-offers-work",
        title: "How Sponster Offers & Earnings Work",
        summary: "Why accurate, deeper MeFile tags optimize both offer relevance and earnings on Sponster.",
        audience: "public",
        always_in_prompt: false,
        published: true,
        display_order: 20,
        body_markdown: """
        On **Sponster**, brands pay you directly for your attention — instead of paying trackers to spy on you.

        ### How to get better offers
        1. **Complete Strong Start Essentials first.** These core traits are the foundation for most campaigns.
        2. **Build accurate depth across categories.** The more real traits you've answered thoughtfully (diet, travel, media, home, hobbies, work), the more specialized, higher-value campaigns can match you.
        3. **Keep your MeFile clean and current.** Resolving red/yellow integrity warnings and refreshing older tags keeps your data-integrity standing strong so advertisers don't skip your profile.
        4. **Stay honest.** Better, deeper, truthful tags optimize both **usefulness** (offers you actually care about) and **revenue** (better-matched campaigns tend to pay more per view).

        ### What Qadabra never does
        Qadabra never sells your raw identity to advertisers. Matching happens privately against your self-declared MeFile tags, and you choose which ads to engage with.
        """
      },
      %{
        slug: "tag-integrity",
        title: "MeFile Integrity Warnings, Conflicts & Freshness",
        summary: "What yellow and red MeFile warnings mean and how to refresh, trim, or confirm them.",
        audience: "public",
        always_in_prompt: false,
        published: true,
        display_order: 30,
        body_markdown: """
        Qadabra automatically checks your MeFile for signals that might make advertisers skeptical of tag quality:

        - **Stale or expired tags (Yellow / Red):** Older declarations may be out of date. If they're still accurate, you can refresh them in one step (in MeFile Builder or by replying **Yes** to Qai) to stamp them current.
        - **Too many tags on one trait:** Selecting too many options on a multi-select trait can look like over-tagging. Trim down to the choices that genuinely fit you best — or, if every single selection is truly accurate and equal priority, choose **Confirm all** to verify them as-is.
        - **Tag conflicts:** Occasionally two tags look contradictory (for example, conflicting lifestyle or household answers). Update whichever changed, or confirm both if they're genuinely true together.

        Keeping warnings clear protects your MeFile's credibility and helps you qualify for stronger offers.
        """
      },
      %{
        slug: "privacy-and-mecp",
        title: "Privacy, Qai & Connecting Other AIs (MeCP)",
        summary: "How Qai keeps your MeFile private, need-to-know, and 'do not remember' by default — even when linked to external AIs.",
        audience: "public",
        always_in_prompt: false,
        published: true,
        display_order: 40,
        body_markdown: """
        ### Private by design
        - **Fleeting by default:** In-app Qai chats auto-expire (24 hours by default) unless you explicitly preserve a chat; Messages threads follow your rolling retention window (14 days by default).
        - **Anonymous provider routing:** Requests to AI models go through Qadabra's pooled account with ephemeral session IDs — never your name or phone number.

        ### Connecting other AIs via MeCP
        When you want a broader AI model or agent (such as Claude, with support expanding across major consumer AIs) to help with open-ended work while still knowing your preferences, you can link it via **MeCP** in **AI Connectors**:
        - **Need-to-know per task:** You control scope (which categories) and disclosure budgets, and every access is logged.
        - **"Do not remember" by default:** MeCP instructs connected models and agents not to store, cache, or recreate your MeFile in their memory. **Qai / MeCP remains the living source of truth.**
        - **Protected Qai actions stay with Qai:** External AIs cannot directly edit or delete your MeFile, check Sponster ads/earnings, or change your alerts — they'll send you straight back to Qai for those.
        - **Revocable anytime:** Pause or revoke any connector with one tap in **AI Connectors**.
        """
      },
      %{
        slug: "qai-messages",
        title: "Using Qai in Messages",
        summary: "Tips and texting commands for chatting with Qai over Apple Messages / SMS.",
        audience: "public",
        always_in_prompt: false,
        published: true,
        display_order: 50,
        body_markdown: """
        Qai in Messages is your texting-native Qadabra concierge for keeping your MeFile sharp, checking live Sponster ads, and managing alert preferences.

        ### Quick replies when Qai proposes a tag
        - **Yes** — Save the tag to your MeFile right away.
        - **Later** — Save a reminder in **MeFile Builder → Suggested by Qai** for later.
        - **No** — Skip it.

        ### Text commands anytime
        - **PAUSE** — Pause proactive Sponster alerts (you can still text Qai anytime).
        - **START** — Turn proactive alerts back on.
        - **STOP** — Opt out of all Qai Messages texts.
        - **FORGET** — Clear your server-side Qai Messages conversation history.

        You can also ask Qai in plain English to adjust your preferred alert hours or quiet hours, check live Sponster offers, or help tackle high-value tags one at a time.
        """
      }
    ]

    rows =
      Enum.map(guides, fn attrs ->
        attrs
        |> Map.update!(:body_markdown, &String.trim/1)
        |> Map.put(:inserted_at, now)
        |> Map.put(:updated_at, now)
      end)

    repo().insert_all("qai_guides", rows, on_conflict: :nothing, conflict_target: [:slug])
  end
end
