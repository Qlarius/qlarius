defmodule Mix.Tasks.Qlarius.AuditAgeGatedCampaigns do
  @shortdoc "Read-only audit of launched campaigns failing age-gate rules and legacy ungated categories"

  @moduledoc """
  Read-only compliance report for Sponster age-gated ad categories.

  Reports:
    1. Launched, non-deactivated campaigns whose current media piece and target
       bands violate `Qlarius.Sponster.Campaigns.AgeGate`.
    2. Legacy ungated `ad_categories` rows whose names/labels suggest an
       age-restricted vertical, with media piece and launched campaign counts.

  Makes no database writes.

      mix qlarius.audit_age_gated_campaigns
  """

  use Mix.Task

  alias Qlarius.Sponster.Campaigns.AgeGate

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.start")

    violations = AgeGate.audit_launched_campaigns()
    legacy_risks = AgeGate.audit_legacy_ad_categories()

    Mix.shell().info("=== Launched campaigns failing age-gate compliance (#{length(violations)}) ===")

    if violations == [] do
      Mix.shell().info("None.")
    else
      Enum.each(violations, fn %{campaign: c, details: details, message: message} ->
        marketer_name = (c.marketer && c.marketer.business_name) || "marketer ##{c.marketer_id}"

        Mix.shell().info(
          "- Campaign ##{c.id} (#{inspect(c.title)}, #{marketer_name}) " <>
            "[#{details.row_id || "?"} #{details.age_min || "?"}+]: #{message}"
        )
      end)
    end

    Mix.shell().info("")

    Mix.shell().info(
      "=== Legacy ungated ad_categories with restricted keywords (#{length(legacy_risks)}) ==="
    )

    if legacy_risks == [] do
      Mix.shell().info("None.")
    else
      Enum.each(legacy_risks, fn %{
                                   category: row,
                                   media_pieces_count: pieces,
                                   launched_campaigns_count: launched
                                 } ->
        Mix.shell().info(
          "- #{row.row_id} | #{row.ad_label} (category: #{row.category_name}) " <>
            "| media_pieces: #{pieces} | launched_campaigns: #{launched}"
        )
      end)
    end
  end
end
