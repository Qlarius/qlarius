defmodule Qlarius.YouData.MeFiles.MeFileTagSuggestion do
  @moduledoc """
  One MeFile's history with one suggested parent trait: how often it was shown
  and whether it was put off. Never holds an answer.
  """
  use Ecto.Schema

  schema "me_file_tag_suggestions" do
    field :shown_count, :integer, default: 0
    field :last_shown_at, :utc_datetime
    field :last_channel, :string
    field :snooze_count, :integer, default: 0
    field :snoozed_until, :utc_datetime
    field :not_interested_at, :utc_datetime
    field :returned_at, :utc_datetime
    field :declined_for_good, :boolean, default: false

    belongs_to :me_file, Qlarius.YouData.MeFiles.MeFile
    belongs_to :trait, Qlarius.YouData.Traits.Trait

    timestamps(type: :utc_datetime)
  end
end
