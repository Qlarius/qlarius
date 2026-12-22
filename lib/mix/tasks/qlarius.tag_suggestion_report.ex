defmodule Mix.Tasks.Qlarius.TagSuggestionReport do
  @shortdoc "Prints rollout totals for suggested tags"
  @moduledoc """
  Prints totals from `Qlarius.YouData.TagRecommendations.Report`.

      mix qlarius.tag_suggestion_report
      mix qlarius.tag_suggestion_report --days 7
  """

  use Mix.Task

  alias Qlarius.YouData.TagRecommendations.Report

  @requirements ["app.start"]

  @impl true
  def run(args) do
    {opts, _rest} = OptionParser.parse!(args, strict: [days: :integer])
    opts |> Report.build() |> inspect(pretty: true) |> Mix.shell().info()
  end
end
