defmodule Qlarius.YouData.TagRecommendations.Rollout do
  @moduledoc """
  Rollout switches, read from global variables so a change needs no deploy.

    * `MEFILE_BUILDER_MODE` — `guided` (default) or `index` to roll back to the
      Index alone.
    * `MEFILE_SCORING_MODE` — `off` (default), `shadow` to compute and log
      personalized ranking without using it, or `on`.
    * `MEFILE_SUGGESTIONS_QAI` — `on` lets Qai offer the shared short menu.
    * `MEFILE_SUGGESTIONS_CONTEXTUAL` — `on` shows a suggestion on Home and on
      an empty Ads page.
  """

  alias Qlarius.System

  def builder_mode do
    if System.get_global_variable("MEFILE_BUILDER_MODE") == "index", do: :index, else: :guided
  end

  def scoring_mode do
    case System.get_global_variable("MEFILE_SCORING_MODE") do
      "shadow" -> :shadow
      "on" -> :on
      _ -> :off
    end
  end

  def qai?, do: System.get_global_variable("MEFILE_SUGGESTIONS_QAI") == "on"

  def contextual?, do: System.get_global_variable("MEFILE_SUGGESTIONS_CONTEXTUAL") == "on"
end
