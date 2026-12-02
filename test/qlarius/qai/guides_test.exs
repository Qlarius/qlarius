defmodule Qlarius.Qai.GuidesTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Qai
  alias Qlarius.Qai.{Guide, Guides}
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Tools
  alias Qlarius.System, as: QlariusSystem

  describe "CRUD and visibility" do
    test "creates, updates, auto-slugifies, and deletes guides" do
      {:ok, guide} =
        Guides.create_guide(%{
          title: "Custom Tag Coaching Tips",
          summary: "Short summary for testing.",
          body_markdown: "Always be accurate and specific.",
          audience: "public",
          published: true,
          display_order: 25
        })

      assert guide.slug == "custom-tag-coaching-tips"
      assert Guides.get_guide_by_slug("custom-tag-coaching-tips").id == guide.id

      {:ok, updated} = Guides.update_guide(guide, %{audience: "qai_only"})
      assert updated.audience == "qai_only"

      {:ok, _} = Guides.delete_guide(updated)
      assert is_nil(Guides.get_guide_by_slug("custom-tag-coaching-tips"))
    end

    test "list_public_guides excludes qai_only and draft guides" do
      {:ok, pub} =
        Guides.create_guide(%{
          slug: "test-pub-guide",
          title: "Public Guide",
          summary: "Visible publicly",
          body_markdown: "Public body",
          audience: "public",
          published: true
        })

      {:ok, _draft} =
        Guides.create_guide(%{
          slug: "test-draft-guide",
          title: "Draft Guide",
          summary: "Not published",
          body_markdown: "Draft body",
          audience: "public",
          published: false
        })

      {:ok, _internal} =
        Guides.create_guide(%{
          slug: "test-internal-guide",
          title: "Internal Coaching Rule",
          summary: "Internal only",
          body_markdown: "Internal body",
          audience: "qai_only",
          published: true
        })

      public_slugs = Enum.map(Guides.list_public_guides(), & &1.slug)
      assert pub.slug in public_slugs
      refute "test-draft-guide" in public_slugs
      refute "test-internal-guide" in public_slugs
    end
  end

  describe "external QAI_PUBLIC_GUIDES_URL global variable" do
    test "silently ignores missing, blank, or invalid QAI_PUBLIC_GUIDES_URL without error" do
      {:ok, guide} =
        Guides.create_guide(%{
          slug: "test-no-url-guide",
          title: "No Public URL Yet",
          summary: "Works cleanly before qadabra.co doc exists",
          body_markdown: "Honest, deep tags win.",
          audience: "public",
          published: true
        })

      assert is_nil(Guides.public_guides_url())
      assert is_nil(Guides.public_guide_url(guide))

      {text, is_error} = Guides.format_tool_result("test-no-url-guide")
      refute is_error
      assert text =~ "Honest, deep tags win."
      refute text =~ "Public guide link"

      prompt = Guides.format_prompt_section()
      assert prompt =~ "Do not invent or guess an external help/FAQ URL"

      # Blank or non-http values are also silently ignored
      {:ok, _} = QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "   ")
      assert is_nil(Guides.public_guides_url())

      {:ok, _} = QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "not-a-url")
      assert is_nil(Guides.public_guides_url())
      assert is_nil(Guides.public_guide_url(guide))
    end

    test "resolves single URL and {slug} template URLs from QAI_PUBLIC_GUIDES_URL" do
      {:ok, pub} =
        Guides.create_guide(%{
          slug: "test-external-guide",
          title: "External FAQ Guide",
          summary: "Hosted on qadabra.co",
          body_markdown: "Body text.",
          audience: "public",
          published: true
        })

      {:ok, internal} =
        Guides.create_guide(%{
          slug: "test-internal-only",
          title: "Internal Only",
          summary: "Never linked publicly",
          body_markdown: "Internal.",
          audience: "qai_only",
          published: true
        })

      # Single shared doc URL
      {:ok, _} =
        QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "https://qadabra.co/guides")

      assert Guides.public_guide_url(pub) == "https://qadabra.co/guides"
      assert is_nil(Guides.public_guide_url(internal))

      # Template with {slug}
      {:ok, _} =
        QlariusSystem.set_global_variable(
          "QAI_PUBLIC_GUIDES_URL",
          "https://qadabra.co/guides/{slug}"
        )

      assert Guides.public_guide_url(pub) == "https://qadabra.co/guides/test-external-guide"
      assert is_nil(Guides.public_guide_url(internal))

      # Anchor template with #{slug}
      {:ok, _} =
        QlariusSystem.set_global_variable(
          "QAI_PUBLIC_GUIDES_URL",
          "https://qadabra.co/faq#" <> "{slug}"
        )

      assert Guides.public_guide_url(pub) == "https://qadabra.co/faq#test-external-guide"
    end
  end

  describe "prompt injection and get_qadabra_guide tool" do
    test "format_prompt_section puts always_in_prompt guides inline and others in the index" do
      {:ok, _} =
        Guides.create_guide(%{
          slug: "test-always-on",
          title: "Test Always-On Rule",
          summary: "Always present",
          body_markdown: "Never tell users to pad tags.",
          audience: "qai_only",
          always_in_prompt: true,
          published: true,
          display_order: 1
        })

      {:ok, _} =
        Guides.create_guide(%{
          slug: "test-on-demand",
          title: "Test On-Demand FAQ",
          summary: "Explains deep tagging",
          body_markdown: "Deep accurate tags improve both usefulness and earnings.",
          audience: "public",
          always_in_prompt: false,
          published: true,
          display_order: 2
        })

      {:ok, _} =
        QlariusSystem.set_global_variable(
          "QAI_PUBLIC_GUIDES_URL",
          "https://qadabra.co/guides/{slug}"
        )

      prompt = Guides.format_prompt_section()
      assert prompt =~ "QAI COACHING PLAYBOOK"
      assert prompt =~ "Never tell users to pad tags."
      assert prompt =~ "test-on-demand: Test On-Demand FAQ"
      assert prompt =~ "(https://qadabra.co/guides/test-on-demand)"
    end

    test "Web Qai and Qai Messages both expose and execute get_qadabra_guide" do
      assert Enum.any?(Qai.tool_definitions(), &(&1.name == "get_qadabra_guide"))
      assert Enum.any?(Tools.definitions(), &(&1.name == "get_qadabra_guide"))

      {:ok, %{user: user}} =
        Qlarius.Accounts.register_new_user(%{
          alias: "guide-tool-user-#{System.unique_integer([:positive])}"
        })

      me_file = Qlarius.Accounts.get_me_file_by_user_id(user.id)
      {:ok, grant} = Qai.enable(me_file.id, user.id)

      {:ok, _guide} =
        Guides.create_guide(%{
          slug: "test-offers-coaching",
          title: "Offers Coaching",
          summary: "Coaching summary",
          body_markdown: "Better, deeper, honest tags optimize usefulness and revenue.",
          audience: "public",
          published: true
        })

      {:ok, _} =
        QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "https://qadabra.co/faq")

      web_handler = Qai.tool_handler(grant)

      {web_result, web_err} =
        web_handler.("get_qadabra_guide", %{"topic" => "test-offers-coaching"})

      refute web_err
      assert web_result =~ "Better, deeper, honest tags"
      assert web_result =~ "https://qadabra.co/faq"

      {:ok, conn} =
        Messaging.upsert_connection(me_file.id, %{
          user_id: user.id,
          phone_e164:
            "+1555123#{System.unique_integer([:positive]) |> rem(9000) |> Kernel.+(1000)}",
          status: "active"
        })

      msg_handler = Tools.handler(user, me_file, grant, conn)

      {msg_result, msg_err} =
        msg_handler.("get_qadabra_guide", %{"topic" => "offers coaching"})

      refute msg_err
      assert msg_result =~ "Better, deeper, honest tags"
      assert msg_result =~ "https://qadabra.co/faq"
    end

    test "Guide.changeset validates slug format, audience, length caps, and synced always_in_prompt" do
      cs =
        Guide.changeset(%Guide{}, %{
          slug: "!!!",
          title: "X",
          body_markdown: "Body",
          audience: "bogus"
        })

      refute cs.valid?
      assert errors_on(cs)[:audience]

      # Rejects body_markdown over max_body_chars
      too_long =
        Guide.changeset(%Guide{}, %{
          slug: "too-long-guide",
          title: "Too Long",
          body_markdown: String.duplicate("a", Guide.max_body_chars() + 1),
          audience: "public"
        })

      refute too_long.valid?
      assert errors_on(too_long)[:body_markdown]

      # Rejects always_in_prompt over max_always_in_prompt_chars
      too_long_always =
        Guide.changeset(%Guide{}, %{
          slug: "too-long-always",
          title: "Too Long Always",
          body_markdown: String.duplicate("b", Guide.max_always_in_prompt_chars() + 1),
          audience: "qai_only",
          always_in_prompt: true
        })

      refute too_long_always.valid?
      assert errors_on(too_long_always)[:body_markdown]

      # Rejects synced external guides marked always_in_prompt
      synced_always =
        Guide.changeset(%Guide{}, %{
          slug: "public-guide-digest",
          title: "Synced Digest",
          body_markdown: "Short body",
          audience: "public",
          source_url: "https://qadabra.co/guides",
          always_in_prompt: true
        })

      refute synced_always.valid?
      assert errors_on(synced_always)[:always_in_prompt]
    end
  end
end
