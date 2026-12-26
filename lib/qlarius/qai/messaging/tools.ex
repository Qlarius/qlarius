defmodule Qlarius.Qai.Messaging.Tools do
  @moduledoc """
  Tool definitions and in-process handlers for Qai's headless Messages surface:
  MeCP taxonomy search, in-thread MeFile tag propose/confirm, live Sponster
  offer summaries, and conversational notification preference updates.
  """

  import Ecto.Query

  alias Qlarius.Accounts
  alias Qlarius.MeCP
  alias Qlarius.MeCP.AccessLog
  alias Qlarius.MeCP.Suggestions
  alias Qlarius.Notifications
  alias Qlarius.Qai
  alias Qlarius.Qai.Guides
  alias Qlarius.Qai.Messaging
  alias Qlarius.Qai.Messaging.Connection
  alias Qlarius.Qai.Onboarding
  alias Qlarius.Qai.RateLimiter
  alias Qlarius.Qai.TagIntegrity
  alias Qlarius.Qai.TagPolicy
  alias Qlarius.Qai.TagPriorities
  alias Qlarius.Qai.WalletTools
  alias Qlarius.Qlink.Urls
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.CampaignFilters
  alias Qlarius.Sponster.{Offer, Offers}
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.QualityConfirmations
  alias Qlarius.YouData.TagRecommendations.{History, Pause, Rollout}
  alias Qlarius.YouData.Surveys.{SurveyAnswer, SurveyQuestion}
  alias Qlarius.YouData.TraitApplicability
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.YouData.TraitSearch

  def definitions do
    mecp_tools = MeCP.Tools.anthropic_definitions(["search_traits", "ask_me"])

    mecp_tools ++
      [
        %{
          name: "get_trait_options",
          description:
            "Fetch the survey question and exact valid tag options (plus extended survey answer text when available) for a parent MeFile trait before asking the user or proposing a tag.",
          input_schema: %{
            type: "object",
            properties: %{
              trait: %{
                type: "string",
                description: "Exact parent trait name from search_traits or the MeFile capsule."
              }
            },
            required: ["trait"]
          }
        },
        %{
          name: "propose_tag",
          description:
            "Propose a MeFile tag update for the user to confirm in this Messages thread. Always pass exact valid option names (use get_trait_options if unsure; if any value is unmatched, this tool returns the valid options list so you can immediately retry in the same turn). For multi-select traits, include existing values you want to keep alongside new values. Always call propose_tag BEFORE asking the user to reply Yes.",
          input_schema: %{
            type: "object",
            properties: %{
              trait: %{
                type: "string",
                description: "Exact parent trait name from search_traits or the MeFile capsule."
              },
              values: %{
                type: "array",
                items: %{type: "string"},
                description: "Exact child trait option name(s) to set for this trait."
              },
              reason: %{
                type: "string",
                description: "Short note explaining why this tag was proposed."
              },
              next_trait: %{
                type: "string",
                description:
                  "Optional exact parent trait name to follow up on right after the user confirms this proposal — ONLY set when the user's message already hinted at another topic/trait (e.g. 'Health Goals' if they said they want to eat healthier). Omit if no second topic was mentioned."
              }
            },
            required: ["trait", "values"]
          }
        },
        %{
          name: "confirm_tag",
          description:
            "Resolve the currently pending MeFile tag proposal: set confirm=true to tag now after explicit user confirmation (Yes), action='later' to save a reminder in MeFile Builder for later (Later), or confirm=false to dismiss without tagging (No).",
          input_schema: %{
            type: "object",
            properties: %{
              confirm: %{
                type: "boolean",
                description: "Set true when the user confirmed tagging now; false to skip."
              },
              action: %{
                type: "string",
                enum: ["now", "later", "skip"],
                description:
                  "Optional explicit resolution: 'now' (save tag immediately), 'later' (keep reminder in MeFile Builder), or 'skip' (dismiss without tagging)."
              }
            }
          }
        },
        %{
          name: "get_integrity_warnings",
          description:
            "Inspect active MeFile tag integrity warnings (stale or expired tags due for refresh, traits with too many tag values, conflicting tags, or missing companion traits), including exact in-app links for editing.",
          input_schema: %{
            type: "object",
            properties: %{
              trait: %{
                type: "string",
                description:
                  "Optional exact parent trait name to inspect warnings for a single trait. Omit to inspect all active warnings."
              }
            }
          }
        },
        %{
          name: "confirm_tag_quality",
          description:
            "Resolve a MeFile tag integrity warning ONLY after the user explicitly confirms in their latest message: 'confirm_count' marks an over-tagged trait's values as all accurate and equal priority; 'confirm_conflict' marks a flagged conflict as accurate; 'refresh_tags' re-saves a stale or expired trait's current values to mark them fresh.",
          input_schema: %{
            type: "object",
            properties: %{
              action: %{
                type: "string",
                enum: ["confirm_count", "confirm_conflict", "refresh_tags"],
                description: "The integrity confirmation or refresh action to apply."
              },
              trait: %{
                type: "string",
                description:
                  "Exact parent trait name from the MeFile capsule or integrity warnings."
              },
              relationship_ids: %{
                type: "array",
                items: %{type: "integer"},
                description:
                  "Optional relationship IDs for 'confirm_conflict' (defaults to all active conflicts on the trait)."
              }
            },
            required: ["action", "trait"]
          }
        },
        %{
          name: "get_suggested_tags",
          description:
            "Get a short menu of unanswered MeFile tags to suggest next, best first (plus a direct survey link when one applies).",
          input_schema: %{
            type: "object",
            properties: %{
              category: %{
                type: "string",
                description: "Optional trait category name to stay within one part of the MeFile."
              }
            }
          }
        },
        %{
          name: "pace_tag_suggestions",
          description:
            "Record that the user does not want tag suggestions right now: 'done_for_today' when they are done tagging, 'later' to hold one tag back for a while, or 'not_interested' to stop suggesting one tag. Never changes saved tags.",
          input_schema: %{
            type: "object",
            properties: %{
              action: %{type: "string", enum: ["done_for_today", "later", "not_interested"]},
              trait: %{
                type: "string",
                description: "Exact parent trait name. Required for 'later' and 'not_interested'."
              }
            },
            required: ["action"]
          }
        },
        %{
          name: "get_onboarding_status",
          description:
            "Inspect the user's live onboarding progress across all milestones (initial ads, core survey, optional 25-tag goal + best remaining tag picks, notifications, referrals + personal referral link, and mobile app install).",
          input_schema: %{
            type: "object",
            properties: %{
              include_best_tags: %{
                type: "boolean",
                description:
                  "Set true when offering to pick the best remaining tags toward the 25-tag goal."
              }
            }
          }
        },
        %{
          name: "update_onboarding_progress",
          description:
            "Record onboarding step progress so Qai never repeats completed or declined steps. Use action='done' or 'skipped' with a step name, action='later' when the user wants to bail/defer onboarding, or action='complete' when wrapping up.",
          input_schema: %{
            type: "object",
            properties: %{
              action: %{
                type: "string",
                enum: ["done", "skipped", "later", "complete"],
                description:
                  "Use 'done' or 'skipped' for a specific step, 'later' to defer remaining onboarding, or 'complete' when finished."
              },
              step: %{
                type: "string",
                enum: [
                  "initial_ads",
                  "essentials",
                  "post_essentials_ads",
                  "tag_goal_25",
                  "notifications",
                  "referrals",
                  "install_app"
                ],
                description: "Required when action is 'done' or 'skipped'."
              }
            },
            required: ["action"]
          }
        },
        %{
          name: "get_sponster_summary",
          description:
            "Fetch the user's current live Sponster ad count, total potential payout, top offer amount, and /ads link.",
          input_schema: %{
            type: "object",
            properties: %{}
          }
        },
        %{
          name: "update_messaging_preferences",
          description:
            "Update the user's Qai Messages alert preferences when they ask to change alert hours, quiet hours, or pause/mute Sponster alerts.",
          input_schema: %{
            type: "object",
            properties: %{
              enabled: %{type: "boolean", description: "Enable or disable Sponster ad texts."},
              preferred_hours: %{
                type: "array",
                items: %{type: "integer"},
                description: "List of preferred local hours (0-23), e.g. [9, 18] or [19]."
              },
              quiet_hours_start: %{
                type: "integer",
                description: "Quiet hours start hour (0-23), e.g. 22."
              },
              quiet_hours_end: %{
                type: "integer",
                description: "Quiet hours end hour (0-23), e.g. 7."
              },
              pause_days: %{
                type: "integer",
                description: "Optional number of days to pause proactive alerts (1-30)."
              }
            }
          }
        },
        %{
          name: "create_sign_in_link",
          description:
            "Generate a short-lived (10 min), one-time, zero-OTP sign-in link that signs the user into Qadabra and remembers their device. ONLY call when the user asks to sign in, says they are signed out, or asks for a one-tap link into the app without an SMS code.",
          input_schema: %{
            type: "object",
            properties: %{
              destination: %{
                type: "string",
                description:
                  "Optional destination: 'home', 'ads', 'mefile', 'warnings', 'review', 'qai', 'connectors', 'wallet', 'settings', or a local path like '/me_file_builder?trait_id=42'. Defaults to 'home'."
              }
            }
          }
        },
        Qai.guide_tool_definition()
      ] ++ WalletTools.definitions()
  end

  def handler(user, me_file, grant, %Connection{} = connection, opts \\ []) do
    latest_user_message = Keyword.get(opts, :latest_user_message, "")
    had_pending_proposal? = Keyword.get(opts, :had_pending_proposal?, false)
    true_user = Keyword.get(opts, :true_user, user)

    fn name, input ->
      input = input || %{}

      case name do
        name when name in ["search_traits", "ask_me"] ->
          if grant do
            Qai.mecp_tool(grant, name, input, :absolute)
          else
            {"MeCP grant is not active.", true}
          end

        "get_trait_options" ->
          handle_get_trait_options(me_file, input)

        "propose_tag" ->
          if TagPolicy.skip_only?(input["values"]) do
            {:ok, _} = dismiss_pending_tag_proposal(me_file, connection)
            {skip_reply(), false}
          else
            handle_propose_tag(me_file, grant, connection, input)
          end

        "confirm_tag" ->
          handle_confirm_tag(
            user,
            me_file,
            grant,
            connection,
            input,
            latest_user_message,
            had_pending_proposal?
          )

        "get_integrity_warnings" ->
          handle_get_integrity_warnings(me_file, grant, connection, input)

        "confirm_tag_quality" ->
          handle_confirm_tag_quality(
            user,
            me_file,
            grant,
            connection,
            input,
            latest_user_message
          )

        "get_suggested_tags" ->
          handle_get_suggested_tags(me_file, grant, input)

        "pace_tag_suggestions" ->
          handle_pace_tag_suggestions(user, me_file, input)

        "get_onboarding_status" ->
          handle_get_onboarding_status(me_file, true_user, grant, connection, input)

        "update_onboarding_progress" ->
          handle_update_onboarding_progress(me_file, true_user, connection, input)

        "get_sponster_summary" ->
          handle_sponster_summary(me_file)

        "get_wallet_summary" ->
          WalletTools.handle("get_wallet_summary", me_file, user, input, surface: :messages)

        "search_wallet_history" ->
          WalletTools.handle("search_wallet_history", me_file, user, input, surface: :messages)

        "update_messaging_preferences" ->
          handle_update_preferences(me_file, connection, input, latest_user_message)

        "create_sign_in_link" ->
          handle_create_sign_in_link(true_user, input)

        "get_qadabra_guide" ->
          Guides.format_tool_result(input["topic"] || input["slug"] || "")

        other ->
          {"Unknown tool: #{other}", true}
      end
    end
  end

  @doc """
  Generates a rate-limited (5/hour), single-use, 10-minute Qai sign-in URL for
  `true_user` landing at `destination`.
  """
  def generate_sign_in_link(true_user, destination \\ "home") do
    case RateLimiter.check_bucket("qai:signin:#{true_user.id}", 3600, 5) do
      :ok ->
        return_to = resolve_signin_destination(destination)
        token = Accounts.generate_qai_signin_token(true_user, return_to)
        {:ok, public_url("/go/signin/#{token}"), return_to}

      {:deny, _} ->
        {:error, :rate_limited}
    end
  end

  defp handle_create_sign_in_link(true_user, input) do
    destination = Map.get(input, "destination") || "home"

    case generate_sign_in_link(true_user, destination) do
      {:ok, url, _return_to} ->
        {"One-time sign-in link created (valid for 10 minutes, keeps the user signed in on their device after a 1-tap confirm). Put this exact URL on its own final line:\n#{url}",
         false}

      {:error, :rate_limited} ->
        {"Sign-in link limit reached for this hour. The user can wait a little while or sign in at #{public_url("/connect")}.",
         true}
    end
  end

  defp resolve_signin_destination(dest) when is_binary(dest) do
    trimmed = String.trim(dest)

    case String.downcase(trimmed) do
      "" -> "/home"
      "home" -> "/home"
      "ads" -> "/ads"
      "sponster" -> "/ads"
      "mefile" -> "/me_file_builder"
      "me_file" -> "/me_file_builder"
      "tags" -> "/me_file_builder"
      "warnings" -> "/me_file?status=red"
      "review" -> "/me_file?status=yellow"
      "qai" -> "/qai"
      "connectors" -> "/me_file/connectors"
      "wallet" -> "/wallet"
      "notifications" -> "/settings?setting=notifications"
      "referrals" -> "/referrals"
      "settings" -> "/settings"
      _ -> Urls.sanitize_return_to(trimmed) || "/home"
    end
  end

  defp resolve_signin_destination(_), do: "/home"

  def sponster_summary(me_file) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    active_offers =
      from(o in Offer,
        join: c in assoc(o, :campaign),
        as: :campaign,
        where: o.me_file_id == ^me_file.id and o.is_current == true,
        order_by: [desc: o.offer_amt]
      )
      |> CampaignFilters.live_now(now)
      |> Repo.all()

    ad_count = length(active_offers)
    total_value = Offers.total_active_offer_amount(me_file) || Decimal.new(0)
    top_offer = List.first(active_offers)

    %{
      ad_count: ad_count,
      total_value: Decimal.to_string(Decimal.round(total_value, 2)),
      top_offer_amt:
        if(top_offer && top_offer.offer_amt,
          do: Decimal.to_string(Decimal.round(top_offer.offer_amt, 2)),
          else: "0.00"
        ),
      ads_url: public_url("/ads")
    }
  end

  defp handle_get_trait_options(me_file, input) do
    trait_name = Map.get(input, "trait", "")

    case resolve_parent_trait(me_file.id, trait_name) do
      {:builder, id} ->
        {TagPolicy.handoff(id), :handoff}

      {:ok, parent} ->
        question = survey_question_text(parent.id)
        options = format_valid_options(parent)
        current_tags = current_tag_values_for_parent(me_file.id, parent.id)
        builder_url = TagIntegrity.trait_builder_url(parent.id, :absolute)
        survey_id = TagIntegrity.active_survey_id_for_trait(parent.id)

        current_line =
          case current_tags do
            [] -> "Currently tagged on this MeFile: (none yet)"
            values -> "Currently tagged on this MeFile: #{Enum.join(values, ", ")}"
          end

        lines =
          [
            "Trait: #{parent.trait_name}",
            current_line,
            if(question, do: "Survey question: #{question}"),
            "Valid tag options:\n#{options}",
            "Edit in app: #{builder_url}",
            if(survey_id,
              do: "Full survey in app: #{TagIntegrity.survey_builder_url(survey_id, :absolute)}"
            )
          ]
          |> Enum.reject(&is_nil/1)

        {Enum.join(lines, "\n"), false}

      {:error, _reason} ->
        {"Could not resolve that trait. Use search_traits to find the exact trait name.", true}
    end
  end

  defp current_tag_values_for_parent(me_file_id, parent_id) do
    from(mt in Qlarius.YouData.MeFiles.MeFileTag,
      join: t in Trait,
      on: t.id == mt.trait_id,
      where:
        mt.me_file_id == ^me_file_id and
          (t.parent_trait_id == ^parent_id or t.id == ^parent_id),
      order_by: [asc: t.display_order, asc: t.trait_name],
      select: {t.parent_trait_id, t.trait_name, mt.tag_value}
    )
    |> Repo.all()
    |> Enum.map(fn
      {nil, _name, val} when is_binary(val) and val != "" -> String.trim(val)
      {_parent_id, name, _val} when is_binary(name) and name != "" -> String.trim(name)
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @quality_confirmation_window_seconds 1_800

  defp handle_get_integrity_warnings(me_file, grant, connection, input) do
    trait_name = Map.get(input, "trait")

    target =
      if is_binary(trait_name) and trait_name != "",
        do: resolve_parent_trait(me_file.id, trait_name),
        else: {:ok, nil}

    case target do
      {:builder, id} ->
        {TagPolicy.handoff(id), :handoff}

      {:error, _} ->
        {"Could not resolve that trait.", true}

      {:ok, parent} ->
        warnings =
          TagIntegrity.warnings_for_me_file(me_file.id,
            grant: grant,
            url_style: :absolute,
            limit: 10,
            trait_id: parent && parent.id
          )

        maybe_queue_integrity_proposal(connection, warnings, trait_name)
        rendered = TagIntegrity.format_prompt_section(warnings, url_style: :absolute)
        {rendered || "No active MeFile integrity warnings found here.", false}
    end
  end

  defp maybe_queue_integrity_proposal(connection, warnings, trait_name) do
    confirmable = Enum.filter(warnings, &(&1.check in [:count, :conflict] and &1.confirmable?))

    target =
      cond do
        is_binary(trait_name) and String.trim(trait_name) != "" -> List.first(confirmable)
        length(confirmable) == 1 -> hd(confirmable)
        true -> nil
      end

    case build_post_update_pending(target) do
      %{} = proposal ->
        fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection
        _ = Messaging.update_connection(fresh_conn, %{pending_tag_proposal: proposal})
        :ok

      nil ->
        :ok
    end
  end

  defp handle_get_suggested_tags(me_file, grant, input) do
    category_id =
      case Map.get(input, "category") do
        name when is_binary(name) and name != "" ->
          trimmed = String.trim(name)

          Repo.one(
            from c in Qlarius.YouData.Traits.TraitCategory,
              where: fragment("lower(?) = lower(?)", c.name, ^trimmed),
              select: c.id,
              limit: 1
          )

        _ ->
          nil
      end

    data =
      TagPriorities.unanswered_priority_traits(me_file.id,
        grant: grant,
        category_id: category_id,
        only_high_value: true,
        limit: 8,
        url_style: :absolute
      )

    case TagPriorities.format_prompt_section(data) do
      nil ->
        survey_name = data.essentials_survey_name || "ESSENTIALS"

        {"Nothing to suggest right now: the #{survey_name} tags and current picks are filled in.",
         false}

      rendered ->
        {rendered, false}
    end
  end

  defp handle_pace_tag_suggestions(user, me_file, %{"action" => "done_for_today"}) do
    {:ok, _until} = Pause.pause_for_local_day(me_file.id, user)
    {"Tag suggestions are paused until tomorrow. Close warmly without a question.", false}
  end

  defp handle_pace_tag_suggestions(_user, me_file, %{"action" => action, "trait" => name})
       when action in ["later", "not_interested"] do
    case resolve_parent_trait(me_file.id, name) do
      {:ok, parent} ->
        pace(action, me_file.id, parent.id)
        {"Noted. That tag will not be suggested for now.", false}

      {:builder, id} ->
        pace(action, me_file.id, id)
        {"Noted. That tag will not be suggested for now.", false}

      {:error, _reason} ->
        {"Could not resolve that trait. Use its exact name.", true}
    end
  end

  defp handle_pace_tag_suggestions(_user, _me_file, _input),
    do: {"Pass an action, and a trait unless the user is done for today.", true}

  defp pace("later", me_file_id, trait_id), do: History.snooze(me_file_id, trait_id, "qai")

  defp pace("not_interested", me_file_id, trait_id),
    do: History.not_interested(me_file_id, trait_id, "qai")

  defp handle_get_onboarding_status(me_file, true_user, grant, connection, input) do
    fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection

    eval =
      Onboarding.evaluate(me_file,
        connection: fresh_conn,
        true_user: true_user,
        grant: grant,
        include_best_tags: Map.get(input, "include_best_tags", false) == true
      )

    payload = %{
      status: eval.status,
      next_step: eval.next_step,
      steps: eval.steps,
      live_ads: %{
        ad_count: eval.live_ads.ad_count,
        total_value: eval.live_ads.total_value,
        ads_url: eval.live_ads.ads_url
      },
      survey: eval.essentials,
      tags: eval.tags,
      notifications: eval.notifications,
      referrals: eval.referrals,
      install_app: eval.install_app,
      best_remaining_tags: Enum.map(eval.best_remaining_tags, & &1.name)
    }

    {Jason.encode!(payload), false}
  end

  defp handle_update_onboarding_progress(me_file, true_user, connection, input) do
    fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection
    action = Map.get(input, "action")
    step = Map.get(input, "step")

    case action do
      "later" ->
        {:ok, _conn, reply} = Onboarding.defer_onboarding(fresh_conn)
        {Jason.encode!(%{status: "deferred", suggested_reply: reply}), false}

      "complete" ->
        {:ok, _conn, reply} = Onboarding.complete_onboarding(fresh_conn)
        {Jason.encode!(%{status: "completed", suggested_reply: reply}), false}

      step_action when step_action in ["done", "skipped"] ->
        if step in Onboarding.ordered_steps() do
          {:ok, _conn, eval} =
            Onboarding.update_step(fresh_conn, me_file, step, step_action, true_user: true_user)

          {Jason.encode!(%{
             status: eval.status,
             updated_step: step,
             step_status: step_action,
             next_step: eval.next_step,
             steps: eval.steps
           }), false}
        else
          {"Invalid onboarding step #{inspect(step)}.", true}
        end

      other ->
        {"Unsupported onboarding action #{inspect(other)}.", true}
    end
  end

  defp handle_confirm_tag_quality(user, me_file, grant, connection, input, latest_user_message) do
    action = Map.get(input, "action")
    trait_name = Map.get(input, "trait", "")

    case resolve_parent_trait(me_file.id, trait_name) do
      {:builder, id} ->
        maybe_clear_matching_pending_proposal(connection, id)
        {TagPolicy.handoff(id), :handoff}

      {:error, _reason} ->
        {"Could not resolve that trait.", true}

      {:ok, parent} ->
        fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection

        cond do
          not quality_confirmation?(latest_user_message) ->
            {"The user's latest message did not explicitly confirm this integrity action. Ask them to confirm first (e.g. 'Confirm all' or 'Yes, refresh it').",
             true}

          pending_quality_proposal_matches?(fresh_conn.pending_tag_proposal, parent.id, action) ->
            # Only the revalidated pending proposal can authorize a conflict;
            # model-supplied relationship ids never authorize additional writes.
            fresh_conn
            |> commit_validated_proposal(user, me_file, grant)
            |> format_commit_result()

          true ->
            {"No fresh pending integrity confirmation matches #{parent.trait_name} (#{action}). Call get_integrity_warnings for that trait (or propose_tag for stale refreshes) and ask the user to confirm first.",
             true}
        end
    end
  end

  defp pending_quality_proposal_matches?(
         %{"trait_id" => pid, "kind" => kind} = proposal,
         parent_id,
         action
       )
       when pid == parent_id do
    expected_kind =
      case action do
        "confirm_count" -> "confirm_count"
        "confirm_conflict" -> "confirm_conflict"
        "refresh_tags" -> "refresh_stale"
        _ -> nil
      end

    not is_nil(expected_kind) and kind == expected_kind and
      proposal_within_window?(proposal["proposed_at"])
  end

  defp pending_quality_proposal_matches?(_, _, _), do: false

  defp proposal_within_window?(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _offset} ->
        DateTime.diff(DateTime.utc_now(), dt, :second) <= @quality_confirmation_window_seconds

      _ ->
        false
    end
  end

  defp proposal_within_window?(_), do: false

  defp record_quality_access_event(nil, _action, _parent_id), do: :ok

  defp record_quality_access_event(grant, action, parent_id) do
    _ =
      AccessLog.record!(
        grant,
        "suggestion",
        "qai_messages:#{action}:#{parent_id}",
        %{
          "action" => action,
          "channel" => "messages",
          "parent_trait_id" => parent_id
        }
      )

    :ok
  end

  defp maybe_clear_matching_pending_proposal(connection, parent_id) do
    fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection

    case fresh_conn.pending_tag_proposal do
      %{"trait_id" => ^parent_id} ->
        _ = Messaging.update_connection(fresh_conn, %{pending_tag_proposal: nil})
        :ok

      _ ->
        :ok
    end
  end

  defp handle_propose_tag(_me_file, nil, _connection, _input) do
    {"Qai does not have an active MeCP grant to propose MeFile tags.", true}
  end

  defp handle_propose_tag(me_file, grant, connection, input) do
    trait_name = Map.get(input, "trait", "")
    proposed_values = List.wrap(Map.get(input, "values", []))
    reason = Map.get(input, "reason")
    raw_next_trait = Map.get(input, "next_trait")

    case resolve_parent_trait(me_file.id, trait_name) do
      {:builder, id} ->
        maybe_clear_matching_pending_proposal(connection, id)
        {TagPolicy.handoff(id), :handoff}

      {:error, _err_reason} ->
        {"Could not resolve that trait. Use search_traits to find the exact trait name.", true}

      {:ok, parent} ->
        next_trait = normalize_next_trait(me_file.id, raw_next_trait, parent.trait_name)
        answer_texts = survey_answer_texts_by_trait_id(parent.child_traits)

        {matched, unmatched} =
          match_values_with_answers(parent.child_traits, proposed_values, answer_texts)

        options_list = format_valid_options(parent, answer_texts)
        unchanged? = same_as_existing_tags?(me_file.id, parent.id, matched)
        stale_refresh? = unchanged? and TagIntegrity.stale_or_expired?(me_file.id, parent.id)

        cond do
          unmatched != [] ->
            {"Could not match tag value(s) [#{Enum.join(unmatched, ", ")}] for #{parent.trait_name}. Valid tag options are: #{options_list}. Pick the closest valid tag option(s) and call propose_tag again.",
             true}

          matched == [] ->
            {"No valid tag options were supplied for #{parent.trait_name}. Valid tag options are: #{options_list}.",
             true}

          unchanged? and not stale_refresh? ->
            names = Enum.map_join(matched, ", ", & &1.trait_name)

            {"MeFile already has those exact tags (#{names}) for #{parent.trait_name}. Valid tag options are: #{options_list}. Choose a different or additional valid tag option to propose an actual update.",
             true}

          stale_refresh? ->
            proposal =
              %{
                "kind" => "refresh_stale",
                "trait_id" => parent.id,
                "trait_name" => parent.trait_name,
                "child_traits" => Enum.map(matched, &%{"id" => &1.id, "name" => &1.trait_name}),
                "proposed_at" =>
                  DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
              }
              |> maybe_put_proposal_field("next_trait", next_trait)

            fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection
            {:ok, _} = Messaging.update_connection(fresh_conn, %{pending_tag_proposal: proposal})

            names = Enum.map_join(matched, ", ", & &1.trait_name)

            {"Queued stale-tag refresh for #{parent.trait_name}: #{names}. Ask the user to reply Yes to refresh and confirm these values are still current, or tell you what changed.",
             false}

          true ->
            proposed_names = Enum.map(matched, & &1.trait_name)

            suggestion_id =
              upsert_pending_tag_suggestion(me_file.id, grant, parent.id, proposed_names, reason)

            proposal =
              %{
                "kind" => "tag_update",
                "trait_id" => parent.id,
                "trait_name" => parent.trait_name,
                "child_traits" => Enum.map(matched, &%{"id" => &1.id, "name" => &1.trait_name}),
                "suggestion_id" => suggestion_id,
                "proposed_at" =>
                  DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
              }
              |> maybe_put_proposal_field("next_trait", next_trait)

            fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection
            {:ok, _} = Messaging.update_connection(fresh_conn, %{pending_tag_proposal: proposal})

            names = Enum.map_join(matched, ", ", & &1.trait_name)

            {"Queued tag proposal for #{parent.trait_name}: #{names}. Ask the user to reply Yes to tag now, Later to save a reminder in MeFile Builder, or No to skip.",
             false}
        end
    end
  end

  defp normalize_next_trait(me_file_id, raw, current_trait_name) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" ->
        nil

      String.downcase(trimmed) == String.downcase(current_trait_name || "") ->
        nil

      true ->
        case resolve_parent_trait(me_file_id, trimmed) do
          {:ok, parent} ->
            if String.downcase(parent.trait_name) == String.downcase(current_trait_name || ""),
              do: nil,
              else: parent.trait_name

          _ ->
            nil
        end
    end
  end

  defp normalize_next_trait(_, _, _), do: nil

  defp maybe_put_proposal_field(map, _key, nil), do: map
  defp maybe_put_proposal_field(map, _key, ""), do: map
  defp maybe_put_proposal_field(map, key, val), do: Map.put(map, key, val)

  defp upsert_pending_tag_suggestion(me_file_id, grant, parent_id, proposed_names, reason) do
    case Suggestions.create_suggestion(grant, parent_id, %{
           proposed_values: proposed_names,
           reason: reason
         }) do
      {:ok, %{id: id}} ->
        id

      {:ok, :already_suggested} ->
        case Repo.one(
               from(s in Qlarius.MeCP.Suggestions.TagSuggestion,
                 where:
                   s.me_file_id == ^me_file_id and s.trait_id == ^parent_id and
                     s.status == "pending",
                 order_by: [desc: s.id],
                 limit: 1
               )
             ) do
          nil ->
            nil

          existing ->
            attrs =
              %{proposed_values: proposed_names}
              |> then(fn m ->
                if is_binary(reason) and reason != "", do: Map.put(m, :reason, reason), else: m
              end)

            {:ok, updated} =
              existing
              |> Ecto.Changeset.change(attrs)
              |> Repo.update()

            updated.id
        end

      _ ->
        nil
    end
  end

  defp format_valid_options(parent, answer_texts \\ nil) do
    children =
      parent.child_traits
      |> Enum.filter(&(&1.is_active != false and &1.is_skipped_tag != true))
      |> Enum.sort_by(&{&1.display_order || 999_999, &1.id})
      |> Enum.take(40)

    answer_texts = answer_texts || survey_answer_texts_by_trait_id(children)

    Enum.map_join(children, "\n", fn child ->
      "- " <> option_label(child, answer_texts)
    end)
  end

  defp option_label(child, answer_texts) do
    with ext when is_binary(ext) <- Map.get(answer_texts, child.id),
         true <- normalize_label(ext) != normalize_label(child.trait_name) do
      "#{child.trait_name} (#{ext})"
    else
      _ -> child.trait_name
    end
  end

  defp match_values_with_answers(child_traits, proposed_values, answer_texts) do
    {matched, unmatched} = TraitSearch.match_values(child_traits, proposed_values)

    if unmatched == [] or map_size(answer_texts) == 0 do
      {matched, unmatched}
    else
      by_answer_text =
        Enum.reduce(child_traits, %{}, fn child, acc ->
          case Map.get(answer_texts, child.id) do
            ext when is_binary(ext) -> Map.put_new(acc, normalize_label(ext), child)
            _ -> acc
          end
        end)

      {extra_matched, still_unmatched} =
        Enum.reduce(unmatched, {[], []}, fn val, {ok, bad} ->
          case Map.get(by_answer_text, normalize_label(val)) do
            %Trait{} = child -> {[child | ok], bad}
            nil -> {ok, [val | bad]}
          end
        end)

      all_matched = Enum.uniq_by(matched ++ Enum.reverse(extra_matched), & &1.id)
      {all_matched, Enum.reverse(still_unmatched)}
    end
  end

  defp survey_question_text(parent_trait_id) do
    from(sq in SurveyQuestion,
      where: sq.trait_id == ^parent_trait_id and not is_nil(sq.text),
      order_by: [asc: sq.id],
      limit: 1,
      select: sq.text
    )
    |> Repo.one()
    |> clean_survey_text()
  end

  defp survey_answer_texts_by_trait_id([]), do: %{}

  defp survey_answer_texts_by_trait_id(children) do
    ids = Enum.map(children, & &1.id)

    from(sa in SurveyAnswer,
      where: sa.trait_id in ^ids and not is_nil(sa.text),
      order_by: [asc: sa.id],
      select: {sa.trait_id, sa.text}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {trait_id, raw_text}, acc ->
      case clean_survey_text(raw_text) do
        nil -> acc
        cleaned -> Map.put_new(acc, trait_id, cleaned)
      end
    end)
  end

  defp clean_survey_text(nil), do: nil

  defp clean_survey_text(text) when is_binary(text) do
    cleaned =
      text
      |> String.replace(~r/<[^>]+>/, " ")
      |> String.replace(~r/\s+/, " ")
      |> String.trim()

    if cleaned == "", do: nil, else: cleaned
  end

  defp normalize_label(text) when is_binary(text) do
    text
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/\s+/, " ")
  end

  defp normalize_label(_), do: ""

  defp same_as_existing_tags?(me_file_id, parent_id, matched) do
    existing_ids =
      from(mt in Qlarius.YouData.MeFiles.MeFileTag,
        join: t in Trait,
        on: t.id == mt.trait_id,
        where: mt.me_file_id == ^me_file_id and t.parent_trait_id == ^parent_id,
        select: mt.trait_id
      )
      |> Repo.all()
      |> MapSet.new()

    proposed_ids = MapSet.new(matched, & &1.id)
    MapSet.equal?(existing_ids, proposed_ids)
  end

  @affirmative_phrases MapSet.new([
                         "y",
                         "yes",
                         "yep",
                         "yeah",
                         "yup",
                         "ya",
                         "sure",
                         "ok",
                         "okay",
                         "k",
                         "confirm",
                         "confirmed",
                         "save",
                         "save it",
                         "add it",
                         "do it",
                         "go ahead",
                         "sounds good",
                         "please",
                         "yes please",
                         "yep please",
                         "yeah please",
                         "sure thing",
                         "absolutely",
                         "definitely"
                       ])

  @later_phrases MapSet.new([
                   "later",
                   "later please",
                   "remind",
                   "remind me",
                   "remind me later",
                   "save for later",
                   "not now",
                   "not right now",
                   "maybe later",
                   "note",
                   "make a note",
                   "queue",
                   "queue it",
                   "builder"
                 ])

  @done_phrases MapSet.new([
                  "done for now",
                  "done for today",
                  "im done",
                  "i m done",
                  "im done for now",
                  "i m done for now",
                  "thats it for now",
                  "that s it for now",
                  "thats all for now",
                  "that s all for now",
                  "all for now",
                  "no more tags",
                  "good for now",
                  "im good for now",
                  "i m good for now"
                ])

  @negative_phrases MapSet.new([
                      "n",
                      "no",
                      "nope",
                      "nah",
                      "cancel",
                      "skip",
                      "prefer not to say",
                      "pass",
                      "nevermind",
                      "never mind",
                      "no thanks",
                      "no thank you",
                      "dont",
                      "don t",
                      "do not"
                    ])

  @affirmative_leads MapSet.new(~w(y yes yep yeah yup ya sure ok okay k confirm confirmed))

  @affirmative_modifiers MapSet.new(
                           ~w(please add tag save confirm do go ahead it that this now me for sure thing thanks thank you refresh keep all them accurate)
                         )

  @quality_confirm_phrases MapSet.new([
                             "confirm",
                             "confirm all",
                             "confirm all of them",
                             "confirm them",
                             "confirm them all",
                             "confirm both",
                             "confirm as is",
                             "keep all",
                             "keep all of them",
                             "keep them",
                             "keep them all",
                             "keep both",
                             "all accurate",
                             "all are accurate",
                             "they are all accurate",
                             "theyre all accurate",
                             "they re all accurate",
                             "all of them are accurate",
                             "all equal",
                             "all equal priority",
                             "still accurate",
                             "refresh",
                             "refresh it",
                             "refresh them",
                             "yes refresh",
                             "yes refresh it",
                             "yes keep all",
                             "yes confirm all",
                             "yes confirm both"
                           ])

  def affirmative_confirmation?(text) when is_binary(text) do
    if String.contains?(text, "?") do
      false
    else
      normalized = normalize_confirmation_phrase(text)
      words = String.split(normalized, " ", trim: true)

      cond do
        MapSet.member?(@affirmative_phrases, normalized) ->
          true

        length(words) in 2..6 ->
          [first | rest] = words

          MapSet.member?(@affirmative_leads, first) and
            Enum.all?(rest, &MapSet.member?(@affirmative_modifiers, &1))

        true ->
          false
      end
    end
  end

  def affirmative_confirmation?(_), do: false

  def quality_confirmation?(text) when is_binary(text) do
    if String.contains?(text, "?") do
      false
    else
      normalized = normalize_confirmation_phrase(text)

      affirmative_confirmation?(text) or
        MapSet.member?(@quality_confirm_phrases, normalized)
    end
  end

  def quality_confirmation?(_), do: false

  def pending_proposal_kind(%{"kind" => kind})
      when kind in ["tag_update", "refresh_stale", "confirm_count", "confirm_conflict"],
      do: kind

  def pending_proposal_kind(%{"trait_id" => _}), do: "tag_update"
  def pending_proposal_kind(_), do: nil

  def confirms_pending_proposal?(proposal, text) do
    case pending_proposal_kind(proposal) do
      kind when kind in ["confirm_count", "confirm_conflict", "refresh_stale"] ->
        quality_confirmation?(text)

      "tag_update" ->
        affirmative_confirmation?(text)

      _ ->
        false
    end
  end

  def format_fast_confirmation_reply(%{kind: kind} = result, _me_file_id)
      when kind in [:confirm_count, :confirm_conflict] do
    confirmation_reply(result)
  end

  def format_fast_confirmation_reply(%{kind: :refresh_stale} = result, _me_file_id) do
    followup =
      if is_nil(result[:integrity_warning]) and is_binary(result[:next_trait]) and
           result[:next_trait] != "" do
        {:user_hinted_next, result[:next_trait]}
      else
        nil
      end

    confirmation_reply(Map.put(result, :followup, followup))
  end

  def format_fast_confirmation_reply(
        %{parent_id: parent_id, integrity_warning: warning} = result,
        me_file_id
      ) do
    followup =
      cond do
        not is_nil(warning) ->
          nil

        is_binary(result[:next_trait]) and result[:next_trait] != "" ->
          {:user_hinted_next, result[:next_trait]}

        Pause.active?(me_file_id) ->
          :paused

        true ->
          follow_up_context(me_file_id, parent_trait_id_or(parent_id), menu_size())
      end

    record_offered(me_file_id, followup)
    confirmation_reply(Map.put(result, :followup, followup))
  end

  defp menu_size, do: if(Rollout.qai?(), do: 3, else: 2)

  defp record_offered(me_file_id, followup) do
    names = offered_names(followup)

    if names != [] do
      ids =
        Repo.all(
          from t in Trait,
            where: is_nil(t.parent_trait_id) and t.is_active == true and t.trait_name in ^names,
            select: t.id
        )

      History.record_shown(me_file_id, ids, "qai")
    end
  end

  defp offered_names({:same_context, _category, names}), do: names
  defp offered_names({:switch_context_essentials, _category, names, _url}), do: names

  defp offered_names({kind, _category, names})
       when kind in [:switch_context_suggestions, :switch_context_high_value],
       do: names

  defp offered_names(_followup), do: []

  defp parent_trait_id_or(id) when is_integer(id), do: id
  defp parent_trait_id_or(_), do: nil

  def later_confirmation?(text) when is_binary(text) do
    MapSet.member?(@later_phrases, normalize_confirmation_phrase(text))
  end

  def later_confirmation?(_), do: false

  def negative_confirmation?(text) when is_binary(text) do
    MapSet.member?(@negative_phrases, normalize_confirmation_phrase(text))
  end

  def negative_confirmation?(_), do: false

  def confirmation_reply(%{kind: :confirm_count, trait_name: trait_name, count: count}) do
    "Confirmed. All #{count} #{trait_name} tags are marked accurate and equal priority in your MeFile."
  end

  def confirmation_reply(%{kind: :confirm_conflict, trait_name: trait_name}) do
    "Confirmed. Your #{trait_name} tags are marked accurate in your MeFile."
  end

  def confirmation_reply(
        %{
          kind: :refresh_stale,
          trait_name: trait_name,
          names: names,
          integrity_warning: warning
        } = result
      ) do
    append_followup(
      "Refreshed #{trait_name}: #{names} as current in your MeFile.",
      warning,
      result[:followup]
    )
  end

  def confirmation_reply(%{
        trait_name: trait_name,
        names: names,
        integrity_warning: warning,
        followup: followup
      }) do
    append_followup("Nice! Tagged #{trait_name}: #{names} in your MeFile.", warning, followup)
  end

  defp append_followup(base, warning, followup) do
    [base, warning_text(warning) || followup_text(followup)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp warning_text(%{check: :count, confirmable?: true} = w) do
    limit_text =
      if is_integer(w.count_limit),
        do: "#{w.count_limit} or fewer is ideal",
        else: "fewer is usually stronger"

    "Heads up: that's #{w.value_count} tags (#{limit_text}), and some advertisers may skip very long lists.\n\nReply with your top picks to trim it, or 'Confirm all' if every one is accurate and equal priority. You can also trim it in the app.\n#{w.builder_url}"
  end

  defp warning_text(%{check: :conflict, confirmable?: true} = w) do
    "Heads up: #{w.text}\n\nTell me if one changed, or reply 'Confirm' if both are accurate. You can also adjust it in the app.\n#{w.builder_url}"
  end

  defp warning_text(_warning), do: nil

  defp followup_text({:user_hinted_next, trait}) when is_binary(trait) and trait != "",
    do: "Next up from what you mentioned: want to tag #{trait} now?"

  defp followup_text({:same_context, category, [_ | _] = traits}),
    do: menu("Want to tag something else#{in_category(category)}?", traits)

  defp followup_text({:switch_context_essentials, category, [_ | _] = traits, _url}) do
    menu(
      "You're all set#{on_category(category)}. Want to add one of your #{TagPriorities.essentials_survey_name()} tags?",
      traits
    )
  end

  defp followup_text({kind, category, [_ | _] = traits})
       when kind in [:switch_context_suggestions, :switch_context_high_value],
       do: menu("You're all set#{on_category(category)}. Want to tag something else?", traits)

  defp followup_text({:switch_context_integrity, category, warning}),
    do:
      "You're all set#{on_category(category)}. Want to review your #{warning.trait_name} tags next, or are you done for now?"

  defp followup_text({:switch_context_open, category}),
    do:
      "You're all set#{on_category(category)}. Want to tag another part of your MeFile, or are you done for now?"

  defp followup_text(_followup), do: nil

  defp menu(question, traits) do
    choices = Enum.map_join(traits, "\n", &"- #{&1}")
    "#{question}\n\n#{choices}\n\nReply with one, or say Done for now."
  end

  defp in_category(name) when is_binary(name) and name != "", do: " in #{name}"
  defp in_category(_name), do: ""

  defp on_category(name) when is_binary(name) and name != "", do: " on #{name}"
  defp on_category(_name), do: ""

  def later_reply(trait_name, names) when is_binary(names) and names != "" do
    "Got it. I saved #{trait_name}: #{names} in MeFile Builder for whenever you're ready."
  end

  def later_reply(trait_name, _names) do
    "Got it. You can review your #{trait_name} tags anytime in the app.\n#{TagIntegrity.trait_builder_url(trait_name, :absolute)}"
  end

  def skip_reply do
    "No problem — I skipped that tag."
  end

  @doc """
  True when a short reply says the person is finished tagging for now.
  """
  def done_for_now?(text) when is_binary(text),
    do: MapSet.member?(@done_phrases, normalize_confirmation_phrase(text))

  def done_for_now?(_text), do: false

  @doc "Pauses tag suggestions everywhere for the day and returns the sign-off."
  def finish_tagging(user, me_file, grant, connection) do
    _ = defer_pending_tag_proposal(me_file, grant, connection)
    {:ok, _until} = Pause.pause_for_local_day(me_file.id, user)
    "Sounds good. Your MeFile will be here whenever you want to add a tag."
  end

  defp normalize_confirmation_phrase(text) do
    text
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/[^\w\s]/u, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  @doc """
  Commits the connection's currently pending tag or quality proposal to the
  MeFile, records the MeCP access event, and either clears `pending_tag_proposal`
  or queues a post-update integrity confirmation if the saved trait now triggers
  a confirmable count or conflict warning.
  Used by both the zero-LLM fast paths and the `confirm_tag` tool.
  """
  def commit_pending_tag_proposal(user, me_file, grant, connection) do
    fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection
    commit_validated_proposal(fresh_conn, user, me_file, grant)
  end

  # Pending JSON can outlive a classification change, a moved answer or a
  # relationship edit. Never trust its saved names, summary or URLs.
  def validate_pending(me_file_id, grant, %{"trait_id" => id} = proposal) when is_integer(id) do
    with %Trait{parent_trait_id: nil} = parent <- Repo.get(Trait, id),
         :ok <- TagPolicy.check(me_file_id, parent) do
      proposal =
        proposal
        |> Map.delete("summary")
        |> Map.put("trait_name", parent.trait_name)
        |> Map.put("builder_url", TagIntegrity.trait_builder_url(id, :absolute))

      case pending_proposal_kind(proposal) do
        "confirm_count" ->
          {:ok, proposal}

        "confirm_conflict" ->
          allowed =
            me_file_id
            |> TagIntegrity.warnings_for_me_file(grant: grant, trait_id: id, limit: :all)
            |> Enum.filter(&(&1.check == :conflict and &1.confirmable?))
            |> Enum.flat_map(& &1.relationship_ids)

          case proposal["relationship_ids"] do
            [_ | _] = ids ->
              if Enum.all?(ids, &(&1 in allowed)), do: {:ok, proposal}, else: {:builder, id}

            _ ->
              {:builder, id}
          end

        _ ->
          validate_answers(me_file_id, parent, proposal)
      end
    else
      {:builder, _} = blocked -> blocked
      _ -> {:error, :no_pending_proposal}
    end
  end

  def validate_pending(_, _, _), do: {:error, :no_pending_proposal}

  defp validate_answers(me_file_id, parent, %{"child_traits" => [_ | _] = children} = proposal) do
    ids = for %{"id" => id} <- children, is_integer(id), do: id

    names =
      Repo.all(
        from t in Trait,
          where: t.id in ^ids and t.parent_trait_id == ^parent.id and t.is_active == true,
          select: {t.id, t.trait_name}
      )
      |> Map.new()

    if map_size(names) == length(children) and
         (proposal["kind"] != "refresh_stale" or
            same_as_existing_tags?(me_file_id, parent.id, Enum.map(ids, &%{id: &1}))) do
      {:ok, Map.put(proposal, "child_traits", Enum.map(ids, &%{"id" => &1, "name" => names[&1]}))}
    else
      {:builder, parent.id}
    end
  end

  defp validate_answers(_, _, _), do: {:error, :no_pending_proposal}

  defp checked_pending(connection, me_file, grant) do
    case validate_pending(me_file.id, grant, connection.pending_tag_proposal) do
      {:builder, _} = blocked ->
        {:ok, _} = Messaging.update_connection(connection, %{pending_tag_proposal: nil})
        blocked

      other ->
        other
    end
  end

  defp commit_validated_proposal(fresh_conn, user, me_file, grant) do
    with {:ok, pending} <- checked_pending(fresh_conn, me_file, grant) do
      case pending do
        %{
          "kind" => "confirm_count",
          "trait_id" => parent_id,
          "trait_name" => trait_name
        } = proposal ->
          case QualityConfirmations.confirm(me_file.id, "count", parent_id) do
            :ok ->
              record_quality_access_event(grant, "confirm_count", parent_id)
              {:ok, _} = Messaging.update_connection(fresh_conn, %{pending_tag_proposal: nil})

              {:ok,
               %{
                 kind: :confirm_count,
                 parent_id: parent_id,
                 trait_name: trait_name,
                 count: proposal["count"] || 0
               }}

            :error ->
              {:error, :quality_confirm_failed}
          end

        %{
          "kind" => "confirm_conflict",
          "trait_id" => parent_id,
          "trait_name" => trait_name,
          "relationship_ids" => rel_ids
        }
        when is_list(rel_ids) and rel_ids != [] ->
          results = Enum.map(rel_ids, &QualityConfirmations.confirm(me_file.id, "conflict", &1))

          if :ok in results do
            record_quality_access_event(grant, "confirm_conflict", parent_id)
            {:ok, _} = Messaging.update_connection(fresh_conn, %{pending_tag_proposal: nil})

            {:ok,
             %{
               kind: :confirm_conflict,
               parent_id: parent_id,
               trait_name: trait_name
             }}
          else
            {:error, :quality_confirm_failed}
          end

        %{
          "trait_id" => parent_id,
          "trait_name" => trait_name,
          "child_traits" => children
        } = proposal
        when is_list(children) and children != [] ->
          kind =
            if proposal["kind"] == "refresh_stale", do: :refresh_stale, else: :tag_update

          child_ids = Enum.map(children, & &1["id"])
          id_to_name = Map.new(children, fn c -> {c["id"], c["name"]} end)

          with :ok <-
                 MeFiles.create_replace_mefile_tags(
                   me_file.id,
                   parent_id,
                   child_ids,
                   user.id,
                   id_to_name
                 ) do
            MeFiles.set_tags_source_context(me_file.id, parent_id, "qai_messages_confirmed")

            if grant do
              _ =
                AccessLog.record!(
                  grant,
                  "suggestion",
                  "qai_messages:confirm_tag:#{parent_id}",
                  %{
                    "action" =>
                      if(kind == :refresh_stale, do: "refresh_tags", else: "confirm_tag"),
                    "channel" => "messages",
                    "parent_trait_id" => parent_id,
                    "confirmed_count" => length(child_ids)
                  }
                )
            end

            warning =
              TagIntegrity.post_update_warning(me_file.id, parent_id,
                grant: grant,
                url_style: :absolute
              )

            next_pending = build_post_update_pending(warning)

            {:ok, _} =
              Messaging.update_connection(fresh_conn, %{pending_tag_proposal: next_pending})

            names = Enum.map_join(children, ", ", & &1["name"])

            {:ok,
             %{
               kind: kind,
               parent_id: parent_id,
               trait_name: trait_name,
               names: names,
               integrity_warning: warning,
               next_trait: normalize_next_trait(me_file.id, proposal["next_trait"], trait_name)
             }}
          else
            {:error, :sensitivity_notice_required} ->
              maybe_clear_matching_pending_proposal(fresh_conn, parent_id)
              {:builder, parent_id}

            {:error, _} ->
              {:error, :quality_confirm_failed}
          end

        _ ->
          {:error, :no_pending_proposal}
      end
    end
  end

  defp build_post_update_pending(%{check: :count, confirmable?: true} = w) do
    %{
      "kind" => "confirm_count",
      "trait_id" => w.trait_id,
      "trait_name" => w.trait_name,
      "count" => w.value_count,
      "limit" => w.count_limit,
      "severity" => to_string(w.status),
      "builder_url" => w.builder_url,
      "proposed_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    }
  end

  defp build_post_update_pending(%{check: :conflict, confirmable?: true} = w) do
    %{
      "kind" => "confirm_conflict",
      "trait_id" => w.trait_id,
      "trait_name" => w.trait_name,
      "relationship_ids" => w.relationship_ids,
      "builder_url" => w.builder_url,
      "proposed_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    }
  end

  defp build_post_update_pending(_), do: nil

  @doc """
  Returns trait names currently pending in the user's "Suggested by Qai" queue
  (`mecp_tag_suggestions` with `status == "pending"`), newest first.
  """
  def pending_suggested_trait_names(me_file_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 5)
    max_score = Qlarius.YouData.TagRecommendations.Trust.chat_level(me_file_id)
    exclude_id = Keyword.get(opts, :exclude_trait_id)
    category_id = Keyword.get(opts, :category_id)
    exclude_category_id = Keyword.get(opts, :exclude_category_id)

    base =
      from(s in Qlarius.MeCP.Suggestions.TagSuggestion,
        join: t in Trait,
        as: :applicable_parent,
        on: t.id == s.trait_id,
        where:
          s.me_file_id == ^me_file_id and
            s.status == "pending" and
            is_nil(t.parent_trait_id) and t.sensitivity_score <= ^max_score and
            t.input_type != "single_select_zip",
        where: ^TraitApplicability.predicate(me_file_id, protected_triggers: false),
        order_by: [desc: s.inserted_at, desc: s.id],
        select: {t.id, t.trait_name}
      )

    query =
      base
      |> then(fn q ->
        if is_integer(exclude_id), do: from([s, t] in q, where: t.id != ^exclude_id), else: q
      end)
      |> then(fn q ->
        if is_integer(category_id),
          do: from([s, t] in q, where: t.trait_category_id == ^category_id),
          else: q
      end)
      |> then(fn q ->
        if is_integer(exclude_category_id),
          do:
            from([s, t] in q,
              where: is_nil(t.trait_category_id) or t.trait_category_id != ^exclude_category_id
            ),
          else: q
      end)

    query
    |> Repo.all()
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.take(limit)
    |> Enum.map(&elem(&1, 1))
  end

  @doc """
  Finds up to `limit` unanswered follow-up traits strictly within the same
  category as `parent_trait_id` (same-category pending "Suggested by Qai"
  items first, then unanswered active surveyed traits in that category).
  """
  def related_unanswered_traits(me_file_id, parent_trait_id, limit \\ 2) do
    category_id =
      Repo.one(from t in Trait, where: t.id == ^parent_trait_id, select: t.trait_category_id)

    if is_integer(category_id) do
      same_category_traits(me_file_id, parent_trait_id, category_id, limit)
    else
      []
    end
  end

  @doc """
  Determines the next conversational follow-up after tagging `parent_trait_id`:
  stays in the same category first, and only offers to switch contexts once the
  current category has no remaining unanswered traits.
  """
  def follow_up_context(me_file_id, parent_trait_id, limit \\ 2)

  def follow_up_context(me_file_id, parent_trait_id, limit)
      when is_integer(me_file_id) and is_integer(parent_trait_id) do
    {category_id, category_name} =
      case Repo.one(
             from t in Trait,
               left_join: c in assoc(t, :trait_category),
               where: t.id == ^parent_trait_id,
               select: {t.trait_category_id, c.name}
           ) do
        {cid, cname} -> {cid, cname}
        _ -> {nil, nil}
      end

    same_context =
      if is_integer(category_id),
        do: same_category_traits(me_file_id, parent_trait_id, category_id, limit),
        else: []

    if same_context != [] do
      {:same_context, category_name, same_context}
    else
      high_value =
        TagPriorities.unanswered_priority_traits(me_file_id,
          exclude_trait_ids: [parent_trait_id],
          only_high_value: true,
          limit: limit,
          url_style: :absolute
        )

      essentials =
        high_value.traits
        |> Enum.filter(& &1.essential?)
        |> Enum.take(limit)
        |> Enum.map(& &1.name)

      other_suggested =
        pending_suggested_trait_names(me_file_id,
          exclude_trait_id: parent_trait_id,
          exclude_category_id: category_id,
          limit: limit
        )

      other_high_value =
        high_value.traits
        |> Enum.reject(& &1.essential?)
        |> Enum.take(limit)
        |> Enum.map(& &1.name)

      cond do
        essentials != [] ->
          {:switch_context_essentials, category_name, essentials,
           high_value.essentials_survey_url}

        other_suggested != [] ->
          {:switch_context_suggestions, category_name, other_suggested}

        true ->
          case TagIntegrity.warnings_for_me_file(me_file_id, limit: 3)
               |> Enum.find(&(&1.trait_id != parent_trait_id)) do
            nil ->
              if other_high_value != [] do
                {:switch_context_high_value, category_name, other_high_value}
              else
                {:switch_context_open, category_name}
              end

            warning ->
              {:switch_context_integrity, category_name, warning}
          end
      end
    end
  end

  def follow_up_context(_me_file_id, _parent_trait_id, _limit), do: {:switch_context_open, nil}

  defp same_category_traits(me_file_id, parent_trait_id, category_id, limit) do
    suggested =
      pending_suggested_trait_names(me_file_id,
        exclude_trait_id: parent_trait_id,
        category_id: category_id,
        limit: limit
      )

    remaining = limit - length(suggested)

    if remaining <= 0 do
      suggested
    else
      extra =
        me_file_id
        |> TagPriorities.unanswered_priority_traits(
          category_id: category_id,
          exclude_trait_ids: [parent_trait_id],
          exclude_trait_names: suggested,
          limit: remaining
        )
        |> Map.fetch!(:traits)
        |> Enum.map(& &1.name)

      suggested ++ extra
    end
  end

  @doc """
  Keeps a pending `TagSuggestion` queued in MeFile Builder -> From Recent Chats
  as a reminder for later, and clears `pending_tag_proposal` on the connection
  so the conversation can continue cleanly.
  """
  def defer_pending_tag_proposal(me_file, grant, connection) do
    fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection

    with {:ok, pending} <- checked_pending(fresh_conn, me_file, grant) do
      case pending do
        %{
          "kind" => kind,
          "trait_id" => parent_id,
          "trait_name" => trait_name
        }
        when kind in ["confirm_count", "confirm_conflict"] ->
          {:ok, _} = Messaging.update_connection(fresh_conn, %{pending_tag_proposal: nil})
          {:ok, %{parent_id: parent_id, trait_name: trait_name, names: nil}}

        %{
          "trait_id" => parent_id,
          "trait_name" => trait_name,
          "child_traits" => children
        } = proposal
        when is_list(children) and children != [] ->
          names_list = Enum.map(children, & &1["name"])

          if proposal["kind"] != "refresh_stale" and is_nil(proposal["suggestion_id"]) and
               not is_nil(grant) do
            _ =
              Suggestions.create_suggestion(grant, parent_id, %{
                proposed_values: names_list,
                reason: "Saved from Qai Messages to review later."
              })
          end

          hold_back(me_file.id, parent_id)
          {:ok, _} = Messaging.update_connection(fresh_conn, %{pending_tag_proposal: nil})

          {:ok,
           %{parent_id: parent_id, trait_name: trait_name, names: Enum.join(names_list, ", ")}}

        _ ->
          {:error, :no_pending_proposal}
      end
    end
  end

  @doc """
  Dismisses any queued `TagSuggestion` linked to the pending proposal and clears
  `pending_tag_proposal` on the connection without writing to the MeFile.
  """
  def dismiss_pending_tag_proposal(me_file, connection) do
    fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection

    case fresh_conn.pending_tag_proposal do
      %{"suggestion_id" => suggestion_id} when is_integer(suggestion_id) ->
        _ = Suggestions.dismiss(suggestion_id, me_file.id)

      _ ->
        :ok
    end

    with %{"trait_id" => trait_id} = proposal when is_integer(trait_id) <-
           fresh_conn.pending_tag_proposal,
         "tag_update" <- pending_proposal_kind(proposal) do
      hold_back(me_file.id, trait_id)
    end

    Messaging.update_connection(fresh_conn, %{pending_tag_proposal: nil})
  end

  # A proposal can outlive its trait.
  defp hold_back(me_file_id, trait_id) do
    if Repo.exists?(from t in Trait, where: t.id == ^trait_id),
      do: History.snooze(me_file_id, trait_id, "qai")
  end

  @doc """
  Clears any pending tag proposal on the connection without writing to the MeFile.
  """
  def clear_pending_tag_proposal(connection) do
    fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection
    Messaging.update_connection(fresh_conn, %{pending_tag_proposal: nil})
  end

  defp handle_confirm_tag(
         _user,
         me_file,
         grant,
         connection,
         %{"action" => "later"},
         _latest_user_message,
         _had_pending_proposal?
       ) do
    case defer_pending_tag_proposal(me_file, grant, connection) do
      {:builder, id} ->
        {TagPolicy.handoff(id), :handoff}

      {:ok, %{trait_name: trait_name, names: names}} ->
        {later_reply(trait_name, names), false}

      {:error, :no_pending_proposal} ->
        {"There is no pending tag proposal to save for later.", true}
    end
  end

  defp handle_confirm_tag(
         user,
         me_file,
         grant,
         connection,
         %{"action" => "now"},
         latest_user_message,
         had_pending_proposal?
       ) do
    handle_confirm_tag_now(
      user,
      me_file,
      grant,
      connection,
      latest_user_message,
      had_pending_proposal?
    )
  end

  defp handle_confirm_tag(
         user,
         me_file,
         grant,
         connection,
         %{"confirm" => true},
         latest_user_message,
         had_pending_proposal?
       ) do
    handle_confirm_tag_now(
      user,
      me_file,
      grant,
      connection,
      latest_user_message,
      had_pending_proposal?
    )
  end

  defp handle_confirm_tag(
         _user,
         me_file,
         _grant,
         connection,
         _input,
         _latest_user_message,
         _had_pending_proposal?
       ) do
    {:ok, _} = dismiss_pending_tag_proposal(me_file, connection)
    {"Dismissed the pending tag proposal without saving.", false}
  end

  defp handle_confirm_tag_now(
         user,
         me_file,
         grant,
         connection,
         latest_user_message,
         had_pending_proposal?
       ) do
    cond do
      not had_pending_proposal? ->
        {"Cannot confirm a tag in the same turn it was proposed. Wait for the user to reply Yes, Later, or No.",
         true}

      not quality_confirmation?(latest_user_message) ->
        {"The user's latest message did not explicitly confirm tagging now. Ask them to reply Yes to tag now, Later to save a reminder, or No to skip.",
         true}

      true ->
        commit_pending_tag_proposal(user, me_file, grant, connection)
        |> format_commit_result()
    end
  end

  defp format_commit_result(result) do
    case result do
      {:builder, id} ->
        {TagPolicy.handoff(id), :handoff}

      {:ok, %{kind: :confirm_count, trait_name: trait_name, count: count}} ->
        {"Confirmed all #{count} values for #{trait_name} as accurate and equal priority.", false}

      {:ok, %{kind: :confirm_conflict, trait_name: trait_name}} ->
        {"Confirmed the flagged combination for #{trait_name} as accurate.", false}

      {:ok, %{kind: :refresh_stale} = result} ->
        {confirmation_reply(result), false}

      {:ok, %{trait_name: trait_name, names: names, integrity_warning: warning}}
      when not is_nil(warning) ->
        {confirmation_reply(%{
           trait_name: trait_name,
           names: names,
           integrity_warning: warning,
           followup: nil
         }), false}

      {:ok, %{trait_name: trait_name, names: names, next_trait: next_trait}}
      when is_binary(next_trait) and next_trait != "" ->
        {"Tagged #{trait_name}: #{names} in the user's MeFile. Next user-hinted trait to follow up on: #{next_trait}.",
         false}

      {:ok, %{trait_name: trait_name, names: names}} ->
        {"Tagged #{trait_name}: #{names} in the user's MeFile.", false}

      {:error, :quality_confirm_failed} ->
        {"Could not record the quality confirmation right now.", true}

      {:error, :no_pending_proposal} ->
        {"There is no pending tag proposal waiting for confirmation.", true}
    end
  end

  defp handle_sponster_summary(me_file) do
    summary = sponster_summary(me_file)
    {Jason.encode!(summary), false}
  end

  defp handle_update_preferences(me_file, connection, input, latest_user_message) do
    fresh_conn = Messaging.get_connection_by_me_file(connection.me_file_id) || connection
    existing = Notifications.get_preference(me_file.id, "qai_messages", "ad_count")

    existing_enabled = if(existing, do: existing.enabled, else: true)
    requested_enabled = Map.get(input, "enabled")

    wants_to_enable? =
      requested_enabled == true and (existing_enabled == false or fresh_conn.status == "paused")

    if wants_to_enable? and not explicit_alert_enable_intent?(latest_user_message) do
      {"Proactive alerts are currently off or paused. Ask the user to confirm explicitly (or reply START) before turning alerts back on.",
       true}
    else
      enabled =
        if is_boolean(requested_enabled) do
          requested_enabled
        else
          existing_enabled
        end

      pref_attrs =
        %{
          enabled: enabled,
          preferred_hours:
            case Map.get(input, "preferred_hours") do
              hours when is_list(hours) -> Enum.filter(hours, &(&1 in 0..23))
              _ -> (existing && existing.preferred_hours) || [9, 18]
            end,
          quiet_hours_start:
            parse_hour_time(
              Map.get(input, "quiet_hours_start"),
              (existing && existing.quiet_hours_start) || ~T[22:00:00]
            ),
          quiet_hours_end:
            parse_hour_time(
              Map.get(input, "quiet_hours_end"),
              (existing && existing.quiet_hours_end) || ~T[07:00:00]
            )
        }

      {:ok, updated_pref} =
        Notifications.update_preference(me_file.id, "qai_messages", "ad_count", pref_attrs)

      case Map.get(input, "pause_days") do
        days when is_integer(days) and days > 0 ->
          until =
            DateTime.utc_now()
            |> DateTime.add(min(days, 30) * 86_400, :second)
            |> DateTime.truncate(:second)

          {:ok, _} = Messaging.pause_connection(fresh_conn, until)
          {"Paused proactive Qai alerts for #{min(days, 30)} days.", false}

        _ ->
          if requested_enabled == true and fresh_conn.status == "paused" and
               explicit_alert_enable_intent?(latest_user_message) do
            {:ok, _} = Messaging.resume_connection(fresh_conn)
          end

          {Jason.encode!(%{
             enabled: updated_pref.enabled,
             preferred_hours: updated_pref.preferred_hours,
             quiet_hours_start: Time.to_string(updated_pref.quiet_hours_start),
             quiet_hours_end: Time.to_string(updated_pref.quiet_hours_end)
           }), false}
      end
    end
  end

  defp explicit_alert_enable_intent?(text) when is_binary(text) do
    down = String.downcase(String.trim(text))

    Regex.match?(
      ~r/\b(turn\s+(them\s+|alerts?\s+|pings?\s+|notifications?\s+)?(back\s+)?on|re-?enable|enable\s+(alerts?|pings?|notifications?)|resume\s+(alerts?|pings?|notifications?)|unpause|start\s+(alerts?|pings?|sending)|yes[,!\s]+turn|yes[,!\s]+enable|yes[,!\s]+resume)\b/i,
      down
    )
  end

  defp explicit_alert_enable_intent?(_), do: false

  defp resolve_parent_trait(me_file_id, name) when is_binary(name) do
    trimmed = String.trim(name)

    active_children =
      from c in Trait,
        where: c.is_active == true,
        order_by: [asc: c.display_order, asc: c.trait_name]

    from(t in Trait,
      where:
        is_nil(t.parent_trait_id) and fragment("lower(?) = lower(?)", t.trait_name, ^trimmed),
      limit: 1
    )
    |> Repo.one()
    |> case do
      %Trait{} = parent ->
        with :ok <- TagPolicy.check(me_file_id, parent) do
          {:ok, Repo.preload(parent, child_traits: active_children)}
        end

      nil ->
        {:error, :unknown_trait}
    end
  end

  defp resolve_parent_trait(_, _), do: {:error, :unknown_trait}

  defp parse_hour_time(hour, _fallback) when is_integer(hour) and hour in 0..23 do
    Time.new!(hour, 0, 0)
  end

  defp parse_hour_time(_, fallback), do: fallback

  defp public_url(path) do
    scheme = Application.get_env(:qlarius, :public_app_scheme, "https")
    host = Application.get_env(:qlarius, :public_app_host, "qadabra.app")
    "#{scheme}://#{host}#{path}"
  end
end
