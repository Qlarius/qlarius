defmodule Qlarius.Qai.RouterTest do
  use ExUnit.Case, async: true

  alias Qlarius.Qai.Anthropic.SSE
  alias Qlarius.Qai.{Anthropic, Router}

  describe "SSE parser" do
    test "decodes complete events and buffers partial ones across feeds" do
      chunk1 = ~s(event: message_start\ndata: {"type":"message_start"}\n\ndata: {"ty)
      chunk2 = ~s(pe":"ping"}\n\n)

      {events, buffer} = SSE.feed(SSE.new(), chunk1)
      assert [%{"type" => "message_start"}] = events
      assert buffer != ""

      {events, ""} = SSE.feed(buffer, chunk2)
      assert [%{"type" => "ping"}] = events
    end

    test "ignores undecodable data" do
      {events, ""} = SSE.feed(SSE.new(), "data: not json\n\nevent: only-a-name\n\n")
      assert events == []
    end
  end

  describe "stream_conversation/3" do
    test "streams deltas to the callback and returns the accumulated result" do
      test_pid = self()

      Req.Test.stub(Anthropic, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:request, Jason.decode!(body), conn.req_headers})

        stream_sse(conn, [
          %{
            "type" => "message_start",
            "message" => %{"model" => "claude-sonnet-4-6", "usage" => %{"input_tokens" => 40}}
          },
          %{
            "type" => "content_block_start",
            "index" => 0,
            "content_block" => %{"type" => "text", "text" => ""}
          },
          %{
            "type" => "content_block_delta",
            "index" => 0,
            "delta" => %{"type" => "text_delta", "text" => "Hello"}
          },
          %{
            "type" => "content_block_delta",
            "index" => 0,
            "delta" => %{"type" => "text_delta", "text" => " world"}
          },
          %{"type" => "content_block_stop", "index" => 0},
          %{
            "type" => "message_delta",
            "delta" => %{"stop_reason" => "end_turn"},
            "usage" => %{"output_tokens" => 12}
          },
          %{"type" => "message_stop"}
        ])
      end)

      messages = [%{role: "user", content: "hi"}]

      assert {:ok, result} =
               Router.stream_conversation(
                 messages,
                 [system: "Capsule context here.", session_id: 42],
                 fn {:delta, text} -> send(test_pid, {:delta, text}) end
               )

      assert result.content == "Hello world"
      assert result.model == "claude-sonnet-4-6"
      assert result.stop_reason == "end_turn"
      assert result.usage["input_tokens"] == 40
      assert result.usage["output_tokens"] == 12

      assert_received {:delta, "Hello"}
      assert_received {:delta, " world"}

      assert_received {:request, body, headers}
      assert body["model"] == Router.model_for(:frontier)
      assert body["stream"] == true
      # System goes as a block with a cache breakpoint: the capsule-bearing
      # prefix is byte-stable per session, so later turns read it from cache.
      assert body["system"] == [
               %{
                 "type" => "text",
                 "text" => "Capsule context here.",
                 "cache_control" => %{"type" => "ephemeral"}
               }
             ]

      assert body["metadata"]["user_id"] == Router.ephemeral_id(42)
      assert {"x-api-key", "test-key"} in headers
      assert {"anthropic-version", "2023-06-01"} in headers
    end

    test "an SSE error event surfaces as an api error" do
      Req.Test.stub(Anthropic, fn conn ->
        stream_sse(conn, [
          %{"type" => "message_start", "message" => %{"model" => "m", "usage" => %{}}},
          %{"type" => "error", "error" => %{"type" => "overloaded_error", "message" => "busy"}}
        ])
      end)

      assert {:error, {:api_error, %{"type" => "overloaded_error"}}} =
               Router.stream_conversation([%{role: "user", content: "hi"}], [], fn _ -> :ok end)
    end

    test "a non-200 response surfaces status and decoded body" do
      Req.Test.stub(Anthropic, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(
          401,
          Jason.encode!(%{"error" => %{"type" => "authentication_error"}})
        )
      end)

      assert {:error, {:http, 401, %{"error" => %{"type" => "authentication_error"}}}} =
               Router.stream_conversation([%{role: "user", content: "hi"}], [], fn _ -> :ok end)
    end
  end

  describe "tool loop" do
    test "a Builder handoff ends the turn without replaying the tool input" do
      test_pid = self()

      Req.Test.stub(Anthropic, fn conn ->
        send(test_pid, :model_request)

        Req.Test.json(conn, %{
          "model" => "m",
          "stop_reason" => "tool_use",
          "usage" => %{"input_tokens" => 10},
          "content" => [
            %{
              "type" => "tool_use",
              "id" => "t1",
              "name" => "propose_tag",
              "input" => %{"trait" => "Private Topic", "values" => ["Private Answer"]}
            }
          ]
        })
      end)

      handler = fn "propose_tag", _ ->
        {"MeFile Builder\nhttps://qadabra.app/go/trait/12", :handoff}
      end

      assert {:ok, result} =
               Router.complete_conversation([%{role: "user", content: "please update"}],
                 tool_handler: handler
               )

      assert result.content =~ "/go/trait/12"
      assert result.blocks == []
      assert result.usage["input_tokens"] == 10
      assert_received :model_request
      refute_received :model_request
    end

    test "executes the handler on tool_use and continues the turn" do
      test_pid = self()

      Req.Test.stub(Anthropic, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        body = Jason.decode!(body)
        send(test_pid, {:request, body})

        tool_round? =
          not Enum.any?(body["messages"], fn m ->
            is_list(m["content"]) and Enum.any?(m["content"], &(&1["type"] == "tool_result"))
          end)

        events =
          if tool_round? do
            [
              %{
                "type" => "message_start",
                "message" => %{"model" => "m", "usage" => %{"input_tokens" => 10}}
              },
              %{
                "type" => "content_block_start",
                "index" => 0,
                "content_block" => %{"type" => "text", "text" => ""}
              },
              %{
                "type" => "content_block_delta",
                "index" => 0,
                "delta" => %{"type" => "text_delta", "text" => "Filing that. "}
              },
              %{"type" => "content_block_stop", "index" => 0},
              %{
                "type" => "content_block_start",
                "index" => 1,
                "content_block" => %{
                  "type" => "tool_use",
                  "id" => "tu_1",
                  "name" => "suggest_tag"
                }
              },
              %{
                "type" => "content_block_delta",
                "index" => 1,
                "delta" => %{"type" => "input_json_delta", "partial_json" => ~s({"trait":"Pe)}
              },
              %{
                "type" => "content_block_delta",
                "index" => 1,
                "delta" => %{
                  "type" => "input_json_delta",
                  "partial_json" => ~s(ts","reason":"got a dog"})
                }
              },
              %{"type" => "content_block_stop", "index" => 1},
              %{
                "type" => "message_delta",
                "delta" => %{"stop_reason" => "tool_use"},
                "usage" => %{"output_tokens" => 9}
              },
              %{"type" => "message_stop"}
            ]
          else
            [
              %{"type" => "message_start", "message" => %{"model" => "m", "usage" => %{}}},
              %{
                "type" => "content_block_start",
                "index" => 0,
                "content_block" => %{"type" => "text", "text" => ""}
              },
              %{
                "type" => "content_block_delta",
                "index" => 0,
                "delta" => %{"type" => "text_delta", "text" => "Queued for review."}
              },
              %{
                "type" => "message_delta",
                "delta" => %{"stop_reason" => "end_turn"},
                "usage" => %{"output_tokens" => 4}
              },
              %{"type" => "message_stop"}
            ]
          end

        stream_sse(conn, events)
      end)

      handler = fn name, input ->
        send(test_pid, {:tool_call, name, input})
        {~s({"status":"queued"}), false}
      end

      tools = [%{name: "suggest_tag", description: "d", input_schema: %{"type" => "object"}}]

      assert {:ok, result} =
               Router.stream_conversation(
                 [%{role: "user", content: "I got a dog"}],
                 [tools: tools, tool_handler: handler],
                 fn _ -> :ok end
               )

      # Text concatenates across the tool round-trip; the turn ends normally.
      assert result.content == "Filing that. Queued for review."
      assert result.stop_reason == "end_turn"

      # Both rounds bill; the turn's usage is the sum.
      assert result.usage["input_tokens"] == 10
      assert result.usage["output_tokens"] == 13

      # The streamed partial JSON decoded into one handler call.
      assert_received {:tool_call, "suggest_tag", %{"trait" => "Pets", "reason" => "got a dog"}}

      # The follow-up request echoed the assistant turn and carried the result.
      assert_received {:request, _first}
      assert_received {:request, second}
      assert [_user, assistant_turn, tool_turn] = second["messages"]
      assert assistant_turn["role"] == "assistant"

      assert %{"type" => "tool_use", "id" => "tu_1", "name" => "suggest_tag"} =
               Enum.find(assistant_turn["content"], &(&1["type"] == "tool_use"))

      assert [%{"type" => "tool_result", "tool_use_id" => "tu_1"}] = tool_turn["content"]
      assert [%{"name" => "suggest_tag"}] = second["tools"]
    end

    test "without a handler a tool_use stop returns as-is" do
      Req.Test.stub(Anthropic, fn conn ->
        stream_sse(conn, [
          %{"type" => "message_start", "message" => %{"model" => "m", "usage" => %{}}},
          %{
            "type" => "content_block_start",
            "index" => 0,
            "content_block" => %{"type" => "tool_use", "id" => "tu_9", "name" => "suggest_tag"}
          },
          %{"type" => "message_delta", "delta" => %{"stop_reason" => "tool_use"}, "usage" => %{}},
          %{"type" => "message_stop"}
        ])
      end)

      assert {:ok, %{stop_reason: "tool_use"}} =
               Router.stream_conversation([%{role: "user", content: "hi"}], [], fn _ -> :ok end)
    end

    test "with final_round_only: true resets intermediate tool narration, strips it from replay, and returns final round only" do
      {:ok, counter} = Agent.start_link(fn -> 0 end)
      test_pid = self()

      Req.Test.stub(Anthropic, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        turn = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
        send(test_pid, {:turn_request, turn, Jason.decode!(raw)})

        events =
          if turn == 1 do
            [
              %{"type" => "message_start", "message" => %{"model" => "m", "usage" => %{}}},
              %{
                "type" => "content_block_start",
                "index" => 0,
                "content_block" => %{"type" => "text", "text" => ""}
              },
              %{
                "type" => "content_block_delta",
                "index" => 0,
                "delta" => %{"type" => "text_delta", "text" => "Let me check options first!"}
              },
              %{
                "type" => "content_block_start",
                "index" => 1,
                "content_block" => %{
                  "type" => "tool_use",
                  "id" => "tu_1",
                  "name" => "get_trait_options"
                }
              },
              %{
                "type" => "content_block_delta",
                "index" => 1,
                "delta" => %{"type" => "input_json_delta", "partial_json" => ~s({"trait":"Pets"})}
              },
              %{
                "type" => "message_delta",
                "delta" => %{"stop_reason" => "tool_use"},
                "usage" => %{}
              },
              %{"type" => "message_stop"}
            ]
          else
            [
              %{"type" => "message_start", "message" => %{"model" => "m", "usage" => %{}}},
              %{
                "type" => "content_block_start",
                "index" => 0,
                "content_block" => %{"type" => "text", "text" => ""}
              },
              %{
                "type" => "content_block_delta",
                "index" => 0,
                "delta" => %{"type" => "text_delta", "text" => "Shall I tag Pets as Dog?"}
              },
              %{
                "type" => "message_delta",
                "delta" => %{"stop_reason" => "end_turn"},
                "usage" => %{}
              },
              %{"type" => "message_stop"}
            ]
          end

        stream_sse(conn, events)
      end)

      assert {:ok, result} =
               Router.stream_conversation(
                 [%{role: "user", content: "add dog"}],
                 [
                   final_round_only: true,
                   tools: [%{name: "get_trait_options", description: "d", input_schema: %{}}],
                   tool_handler: fn _name, _input -> {"Valid: Dog", false} end
                 ],
                 fn event -> send(test_pid, {:stream_event, event}) end
               )

      assert result.content == "Shall I tag Pets as Dog?"
      assert_received {:stream_event, :reset}

      assert_received {:turn_request, 2, body}

      assert [
               %{"role" => "user"},
               %{"role" => "assistant", "content" => [%{"type" => "tool_use", "id" => "tu_1"}]},
               %{"role" => "user"}
             ] = body["messages"]
    end

    test "complete_conversation strips discarded intermediate text from tool-round replay" do
      {:ok, counter} = Agent.start_link(fn -> 0 end)
      test_pid = self()

      Req.Test.stub(Anthropic, fn conn ->
        {:ok, raw, conn} = Plug.Conn.read_body(conn)
        turn = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
        send(test_pid, {:complete_turn, turn, Jason.decode!(raw)})

        if turn == 1 do
          Req.Test.json(conn, %{
            "content" => [
              %{"type" => "text", "text" => "- Goofy\n- Dry"},
              %{
                "type" => "tool_use",
                "id" => "tu_1",
                "name" => "get_trait_options",
                "input" => %{"trait" => "Sense of Humor"}
              }
            ],
            "model" => "m",
            "stop_reason" => "tool_use",
            "usage" => %{}
          })
        else
          Req.Test.json(conn, %{
            "content" => [%{"type" => "text", "text" => "- Goofy\n- Dry\n\nWhich ones fit you?"}],
            "model" => "m",
            "stop_reason" => "end_turn",
            "usage" => %{}
          })
        end
      end)

      assert {:ok, result} =
               Router.complete_conversation(
                 [%{role: "user", content: "show in bullet points?"}],
                 tools: [%{name: "get_trait_options", description: "d", input_schema: %{}}],
                 tool_handler: fn _name, _input -> {"Valid: Goofy, Dry", false} end
               )

      assert result.content == "- Goofy\n- Dry\n\nWhich ones fit you?"

      assert_received {:complete_turn, 2, body}

      assert [
               %{"role" => "user"},
               %{"role" => "assistant", "content" => [%{"type" => "tool_use", "id" => "tu_1"}]},
               %{"role" => "user"}
             ] = body["messages"]
    end

    test "inserts paragraph break between tool rounds when boundary whitespace is absent" do
      {:ok, counter} = Agent.start_link(fn -> 0 end)
      test_pid = self()

      Req.Test.stub(Anthropic, fn conn ->
        turn = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)

        events =
          if turn == 1 do
            [
              %{"type" => "message_start", "message" => %{"model" => "m", "usage" => %{}}},
              %{
                "type" => "content_block_start",
                "index" => 0,
                "content_block" => %{"type" => "text", "text" => ""}
              },
              %{
                "type" => "content_block_delta",
                "index" => 0,
                "delta" => %{"type" => "text_delta", "text" => "Checking taxonomy."}
              },
              %{
                "type" => "content_block_start",
                "index" => 1,
                "content_block" => %{
                  "type" => "tool_use",
                  "id" => "tu_1",
                  "name" => "search_traits"
                }
              },
              %{
                "type" => "content_block_delta",
                "index" => 1,
                "delta" => %{
                  "type" => "input_json_delta",
                  "partial_json" => ~s({"query":"vacation"})
                }
              },
              %{
                "type" => "message_delta",
                "delta" => %{"stop_reason" => "tool_use"},
                "usage" => %{}
              },
              %{"type" => "message_stop"}
            ]
          else
            [
              %{"type" => "message_start", "message" => %{"model" => "m", "usage" => %{}}},
              %{
                "type" => "content_block_start",
                "index" => 0,
                "content_block" => %{"type" => "text", "text" => ""}
              },
              %{
                "type" => "content_block_delta",
                "index" => 0,
                "delta" => %{"type" => "text_delta", "text" => "Found it."}
              },
              %{
                "type" => "message_delta",
                "delta" => %{"stop_reason" => "end_turn"},
                "usage" => %{}
              },
              %{"type" => "message_stop"}
            ]
          end

        stream_sse(conn, events)
      end)

      assert {:ok, result} =
               Router.stream_conversation(
                 [%{role: "user", content: "what about activities?"}],
                 [
                   tools: [%{name: "search_traits", description: "d", input_schema: %{}}],
                   tool_handler: fn _name, _input -> {"Ideal Vacation: Activities", false} end
                 ],
                 fn event -> send(test_pid, {:delta_event, event}) end
               )

      assert result.content == "Checking taxonomy.\n\nFound it."
      assert_received {:delta_event, {:delta, "\n\n"}}
    end
  end

  describe "generate_title/2" do
    test "asks the cheap tier and tidies the reply" do
      test_pid = self()

      Req.Test.stub(Anthropic, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:request, Jason.decode!(body)})

        Req.Test.json(conn, %{
          "content" => [%{"type" => "text", "text" => ~s("Knitting Trip Plans"\n)}],
          "model" => "claude-haiku-4-5",
          "stop_reason" => "end_turn",
          "usage" => %{"output_tokens" => 6}
        })
      end)

      assert {:ok, "Knitting Trip Plans"} = Router.generate_title("help me plan a trip")

      assert_received {:request, body}
      assert body["model"] == Router.model_for(:cheap)
      assert body["max_tokens"] == 64
      assert [%{"role" => "user", "content" => prompt}] = body["messages"]
      assert prompt =~ "<conversation>"
      assert prompt =~ "User: help me plan a trip"
    end

    test "rejects conversational refusals and falls back to a clean derived title on turn 1" do
      Req.Test.stub(Anthropic, fn conn ->
        Req.Test.json(conn, %{
          "content" => [
            %{
              "type" => "text",
              "text" =>
                "I don't have access to your vacation preferences. I don't retain information between chats."
            }
          ],
          "model" => "claude-haiku-4-5",
          "stop_reason" => "end_turn",
          "usage" => %{"output_tokens" => 18}
        })
      end)

      assert {:ok, "Vacation Preferences"} =
               Router.generate_title([
                 %{role: "user", content: "What are my vacation preferences?"},
                 %{role: "assistant", content: "Here are your vacation preferences..."}
               ])
    end

    test "returns :keep when refining an existing title that still fits or on refusal" do
      test_pid = self()

      Req.Test.stub(Anthropic, fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:request, Jason.decode!(body)})

        Req.Test.json(conn, %{
          "content" => [%{"type" => "text", "text" => "KEEP"}],
          "model" => "claude-haiku-4-5",
          "stop_reason" => "end_turn",
          "usage" => %{"output_tokens" => 1}
        })
      end)

      messages =
        for i <- 1..10 do
          role = if rem(i, 2) == 1, do: "user", else: "assistant"
          %{role: role, content: "Turn #{i} about Japan trip"}
        end

      assert {:ok, :keep} = Router.generate_title(messages, current_title: "Japan Trip Planning")

      assert_received {:request, body}
      [%{"content" => prompt}] = body["messages"]
      assert prompt =~ "Current title: Japan Trip Planning"
      assert prompt =~ "Turn 1 about Japan trip"
      assert prompt =~ "..."
      assert prompt =~ "Turn 10 about Japan trip"
      refute prompt =~ "Turn 3 about Japan trip"
    end
  end

  test "ephemeral ids are stable per session and unlinkable to the raw id" do
    id = Router.ephemeral_id(123)
    assert id == Router.ephemeral_id(123)
    assert id != Router.ephemeral_id(124)
    assert String.length(id) == 24
    refute id =~ "123"
  end

  defp stream_sse(conn, events) do
    conn =
      conn
      |> Plug.Conn.put_resp_header("content-type", "text/event-stream")
      |> Plug.Conn.send_chunked(200)

    Enum.reduce(events, conn, fn event, conn ->
      {:ok, conn} =
        Plug.Conn.chunk(conn, "event: #{event["type"]}\ndata: #{Jason.encode!(event)}\n\n")

      conn
    end)
  end
end
