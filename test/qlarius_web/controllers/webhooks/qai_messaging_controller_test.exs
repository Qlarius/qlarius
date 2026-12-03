defmodule QlariusWeb.Webhooks.QaiMessagingControllerTest do
  use QlariusWeb.ConnCase, async: false
  use Oban.Testing, repo: Qlarius.Repo

  alias Qlarius.Jobs.ProcessQaiInboundMessageWorker
  alias Qlarius.Qai.Sessions
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFile

  setup do
    previous_cfg = Application.get_env(:qlarius, :qai_messaging, [])

    Application.put_env(
      :qlarius,
      :qai_messaging,
      Keyword.put(previous_cfg, :sendblue_webhook_secret, "test-sendblue-secret")
    )

    on_exit(fn ->
      Application.put_env(:qlarius, :qai_messaging, previous_cfg)
    end)

    :ok
  end

  describe "GET /qai/contact.vcf" do
    test "serves a valid vCard with Qai contact info and embedded photo", %{conn: conn} do
      conn = get(conn, ~p"/qai/contact.vcf")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") |> List.first() =~ "text/vcard"
      assert conn.resp_body =~ "BEGIN:VCARD"
      assert conn.resp_body =~ "N:;Qai;;;"
      assert conn.resp_body =~ "FN:Qai\r\n"
      assert conn.resp_body =~ "PHOTO;ENCODING=b;TYPE=PNG:"
      assert conn.resp_body =~ "END:VCARD"
    end
  end

  describe "POST /webhooks/qai/sendblue" do
    test "rejects requests with invalid webhook secret", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("sb-signing-secret", "wrong-secret")
        |> post(~p"/webhooks/qai/sendblue", %{
          "message_handle" => "sb_bad_1",
          "from_number" => "+15551112222",
          "content" => "Yo Qai!"
        })

      assert conn.status == 401
      refute_enqueued(worker: ProcessQaiInboundMessageWorker)
    end

    test "fails closed (401) when sendblue_webhook_secret is blank or nil", %{conn: conn} do
      cfg = Application.get_env(:qlarius, :qai_messaging, [])

      for blank_secret <- [nil, ""] do
        Application.put_env(
          :qlarius,
          :qai_messaging,
          Keyword.put(cfg, :sendblue_webhook_secret, blank_secret)
        )

        resp =
          build_conn()
          |> put_req_header("content-type", "application/json")
          |> post(~p"/webhooks/qai/sendblue", %{
            "message_handle" => "sb_blank_secret",
            "from_number" => "+15551112222",
            "content" => "Yo Qai!"
          })

        assert resp.status == 401
      end

      refute_enqueued(worker: ProcessQaiInboundMessageWorker)
      _ = conn
    end

    test "accepts valid webhook, enqueues inbound worker, and deduplicates by external_id", %{
      conn: conn
    } do
      payload = %{
        "message_handle" => "sb_msg_dedup_1",
        "from_number" => "+15551112222",
        "to_number" => "+15550199999",
        "content" => "Yo Qai!",
        "is_outbound" => false
      }

      conn1 =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("sb-signing-secret", "test-sendblue-secret")
        |> post(~p"/webhooks/qai/sendblue", payload)

      assert conn1.status == 200

      [job] = all_enqueued(worker: ProcessQaiInboundMessageWorker)
      assert job.args["external_id"] == "sb_msg_dedup_1"
      assert job.args["provider"] == "sendblue"
      assert job.args["unregistered"] == true
      assert is_binary(job.args["encrypted_from"])
      refute Map.has_key?(job.args, "from_number")
      refute Map.has_key?(job.args, "content")

      # Persist a message with the same external_id to test webhook idempotency
      me_file = Repo.insert!(%MeFile{})
      {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

      {:ok, _} =
        Sessions.add_message(session, "user", "Yo Qai!", external_id: "sb_msg_dedup_1")

      conn2 =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("sb-signing-secret", "test-sendblue-secret")
        |> post(~p"/webhooks/qai/sendblue", payload)

      assert conn2.status == 200
      assert json_response(conn2, 200) == %{"ok" => true}
      assert length(all_enqueued(worker: ProcessQaiInboundMessageWorker)) == 1
    end

    test "registered sender stores message in qai_messages and enqueues only message_id (no PII in Oban args)",
         %{conn: conn} do
      phone = "+15551113344"

      {:ok, %{user: _user, me_file: me_file}} =
        Qlarius.Accounts.register_new_user(%{
          alias: "webhook-reg-#{System.unique_integer([:positive])}",
          mobile_number: phone
        })

      payload = %{
        "message_handle" => "sb_reg_msg_1",
        "from_number" => phone,
        "to_number" => "+15550199999",
        "content" => "Secret private text",
        "is_outbound" => false
      }

      resp =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("sb-signing-secret", "test-sendblue-secret")
        |> post(~p"/webhooks/qai/sendblue", payload)

      assert resp.status == 200

      [job] = all_enqueued(worker: ProcessQaiInboundMessageWorker)
      assert is_integer(job.args["message_id"])
      assert job.args["external_id"] == "sb_reg_msg_1"
      assert job.args["provider"] == "sendblue"
      refute Map.has_key?(job.args, "from_number")
      refute Map.has_key?(job.args, "content")

      stored = Sessions.get_message_with_session(job.args["message_id"])
      assert stored.content == "Secret private text"
      assert stored.session.me_file_id == me_file.id
    end

    test "ignores outbound echo webhooks", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("sb-signing-secret", "test-sendblue-secret")
        |> post(~p"/webhooks/qai/sendblue", %{
          "message_handle" => "sb_out_1",
          "from_number" => "+15550199999",
          "to_number" => "+15551112222",
          "content" => "Hey there",
          "is_outbound" => true
        })

      assert conn.status == 200
      assert json_response(conn, 200) == %{"ok" => true, "ignored" => "outbound_echo"}
      refute_enqueued(worker: ProcessQaiInboundMessageWorker)
    end

    test "does not drop distinct messages missing message_handle when enqueuing Oban jobs", %{
      conn: _conn
    } do
      for {from, text} <- [{"+15551110001", "First"}, {"+15551110002", "Second"}] do
        resp =
          build_conn()
          |> put_req_header("content-type", "application/json")
          |> put_req_header("sb-signing-secret", "test-sendblue-secret")
          |> post(~p"/webhooks/qai/sendblue", %{
            "from_number" => from,
            "content" => text,
            "is_outbound" => false
          })

        assert resp.status == 200
      end

      jobs = all_enqueued(worker: ProcessQaiInboundMessageWorker)
      assert length(jobs) == 2
      assert Enum.all?(jobs, &is_nil(&1.args["external_id"]))
    end

    test "synthesizes deterministic fallback external_id when message_handle is absent but date_sent is present" do
      resp =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("sb-signing-secret", "test-sendblue-secret")
        |> post(~p"/webhooks/qai/sendblue", %{
          "from_number" => "+15551110003",
          "content" => "Hello",
          "date_sent" => "2026-12-01T18:00:00Z",
          "is_outbound" => false
        })

      assert resp.status == 200
      [job] = all_enqueued(worker: ProcessQaiInboundMessageWorker)
      assert String.starts_with?(job.args["external_id"], "sendblue_fp_")
    end
  end

  describe "POST /webhooks/qai/sendblue/status" do
    test "updates delivery_status on matching qai_message", %{conn: conn} do
      me_file = Repo.insert!(%MeFile{})
      {:ok, session} = Sessions.get_or_create_messages_session(me_file.id)

      {:ok, msg} =
        Sessions.add_message(session, "assistant", "Hello!",
          external_id: "sb_status_1",
          delivery_status: "queued"
        )

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("sb-signing-secret", "test-sendblue-secret")
        |> post(~p"/webhooks/qai/sendblue/status", %{
          "message_handle" => "sb_status_1",
          "status" => "DELIVERED"
        })

      assert conn.status == 200
      assert Repo.reload!(msg).delivery_status == "delivered"
    end
  end

  describe "POST /webhooks/qai/local" do
    test "returns 404 when Sendblue adapter is configured or allow_local_webhooks is false" do
      cfg = Application.get_env(:qlarius, :qai_messaging, [])

      # Case 1: allow_local_webhooks disabled
      Application.put_env(
        :qlarius,
        :qai_messaging,
        Keyword.put(cfg, :allow_local_webhooks, false)
      )

      resp1 =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post(~p"/webhooks/qai/local", %{
          "external_id" => "local_blocked_1",
          "from_number" => "+15551112222",
          "content" => "Yo Qai!"
        })

      assert resp1.status == 404

      # Case 2: Sendblue configured as active adapter even if allow_local_webhooks were true
      Application.put_env(
        :qlarius,
        :qai_messaging,
        cfg
        |> Keyword.put(:adapter, Qlarius.Qai.Messaging.Adapters.Sendblue)
        |> Keyword.put(:allow_local_webhooks, true)
      )

      resp2 =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post(~p"/webhooks/qai/local", %{
          "external_id" => "local_blocked_2",
          "from_number" => "+15551112222",
          "content" => "Yo Qai!"
        })

      assert resp2.status == 404
      refute_enqueued(worker: ProcessQaiInboundMessageWorker)
    end
  end
end
