defmodule Qlarius.Qai.Guides.SyncerTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Jobs.SyncQaiPublicGuideWorker
  alias Qlarius.Qai.Guides
  alias Qlarius.Qai.Guides.Syncer
  alias Qlarius.System, as: QlariusSystem

  describe "sync_from_public_url/1" do
    test "silently returns :not_configured when QAI_PUBLIC_GUIDES_URL is unset" do
      assert {:ok, :not_configured} = Syncer.sync_from_public_url()
      assert :ok = SyncQaiPublicGuideWorker.perform(%Oban.Job{args: %{}})
    end

    test "silently skips 404 or network errors without erroring or overwriting guides" do
      {:ok, _} =
        QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "https://qadabra.co/guides")

      not_found_fetcher = fn _url ->
        {:ok, %{status: 404, headers: %{}, body: "Not Found"}}
      end

      assert {:ok, {:skipped, {:http_status, 404}}} =
               Syncer.sync_from_public_url(fetcher: not_found_fetcher)

      assert is_nil(Guides.get_guide_by_slug(Syncer.digest_slug()))

      error_fetcher = fn _url -> {:error, :nxdomain} end

      assert {:ok, {:skipped, :nxdomain}} = Syncer.sync_from_public_url(fetcher: error_fetcher)
    end

    test "fetches HTML, strips nav/scripts, digests into public-guide-digest, and skips LLM when hash unchanged" do
      {:ok, _} =
        QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "https://qadabra.co/guides")

      html = """
      <html>
        <head><title>Qadabra Guides</title><script>console.log('ignored')</script></head>
        <body>
          <nav>Home | Pricing | Login</nav>
          <main>
            <h1>MeFile Tagging Best Practices</h1>
            <p>Honest, specific, and fresh tags unlock better Sponster offers and stronger relevance.</p>
          </main>
          <footer>Copyright Qadabra</footer>
        </body>
      </html>
      """

      fetcher = fn "https://qadabra.co/guides" ->
        {:ok,
         %{status: 200, headers: %{"content-type" => ["text/html; charset=utf-8"]}, body: html}}
      end

      test_pid = self()

      summarizer = fn extracted, opts ->
        send(test_pid, {:summarized, extracted, opts})
        {:ok, "### Public Digest\n- Honest, specific, fresh tags earn better Sponster offers."}
      end

      assert {:ok, :updated, guide} =
               Syncer.sync_from_public_url(fetcher: fetcher, summarizer: summarizer)

      assert guide.slug == Syncer.digest_slug()
      assert guide.source_url == "https://qadabra.co/guides"
      assert is_binary(guide.source_content_hash)
      assert guide.last_synced_at != nil
      assert guide.published == false
      assert guide.always_in_prompt == false
      assert guide.body_markdown =~ "Honest, specific, fresh tags earn better Sponster offers."
      assert [%{action: "synced", actor_type: "syncer"} | _] = Guides.list_revisions(guide)

      assert_received {:summarized, extracted, [source_url: "https://qadabra.co/guides"]}
      assert extracted =~ "MeFile Tagging Best Practices"
      refute extracted =~ "console.log"
      refute extracted =~ "Copyright Qadabra"

      # Second run with identical HTML detects unchanged hash and skips summarizer completely
      assert {:ok, :unchanged, _same} =
               Syncer.sync_from_public_url(fetcher: fetcher, summarizer: summarizer)

      refute_received {:summarized, _, _}

      # Changed HTML triggers a fresh digest
      updated_html = String.replace(html, "stronger relevance", "higher-value campaigns")

      updated_fetcher = fn _url ->
        {:ok, %{status: 200, headers: %{"content-type" => "text/html"}, body: updated_html}}
      end

      assert {:ok, :updated, refreshed} =
               Syncer.sync_from_public_url(fetcher: updated_fetcher, summarizer: summarizer)

      assert refreshed.source_content_hash != guide.source_content_hash
      assert_received {:summarized, new_extracted, _}
      assert new_extracted =~ "higher-value campaigns"
    end

    test "falls back cleanly to extracted text when summarizer is unavailable" do
      {:ok, _} =
        QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "https://qadabra.co/guides")

      fetcher = fn _url ->
        {:ok,
         %{
           status: 200,
           headers: %{"content-type" => "text/markdown"},
           body: "## Qadabra FAQ\nNever stuff tags — keep them honest and fresh."
         }}
      end

      failing_summarizer = fn _text, _opts -> {:error, :not_configured} end

      assert {:ok, :updated, guide} =
               Syncer.sync_from_public_url(fetcher: fetcher, summarizer: failing_summarizer)

      assert guide.published == false
      assert guide.always_in_prompt == false
      assert guide.body_markdown =~ "Never stuff tags"
    end

    test "SafeFetch blocks non-HTTPS and private/loopback addresses cleanly" do
      {:ok, _} =
        QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "http://qadabra.co/guides")

      assert {:ok, {:skipped, :image_not_https}} = Syncer.sync_from_public_url()

      {:ok, _} =
        QlariusSystem.set_global_variable("QAI_PUBLIC_GUIDES_URL", "https://127.0.0.1/guides")

      assert {:ok, {:skipped, :image_host_blocked}} = Syncer.sync_from_public_url()
    end
  end
end
