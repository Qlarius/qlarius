defmodule Qlarius.Timezones do
  @moduledoc """
  US timezone definitions and helpers.
  """

  @us_timezones %{
    "Eastern" => "America/New_York",
    "Central" => "America/Chicago",
    "Mountain" => "America/Denver",
    "Mountain (Arizona)" => "America/Phoenix",
    "Pacific" => "America/Los_Angeles",
    "Alaska" => "America/Anchorage",
    "Hawaii" => "America/Honolulu",
    "Puerto Rico" => "America/Puerto_Rico"
  }

  @default_timezone "America/New_York"
  @pacific_timezone "America/Los_Angeles"

  def list do
    # Return in chronological order (east to west across US)
    [
      {"Puerto Rico", "America/Puerto_Rico"},
      {"Eastern", "America/New_York"},
      {"Central", "America/Chicago"},
      {"Mountain", "America/Denver"},
      {"Mountain (Arizona)", "America/Phoenix"},
      {"Pacific", "America/Los_Angeles"},
      {"Alaska", "America/Anchorage"},
      {"Hawaii", "America/Honolulu"}
    ]
  end

  def get_label(iana_timezone) do
    @us_timezones
    |> Enum.find(fn {_label, iana} -> iana == iana_timezone end)
    |> case do
      {label, _iana} -> label
      nil -> iana_timezone
    end
  end

  def default do
    @default_timezone
  end

  def pacific, do: @pacific_timezone

  def iana_names do
    Enum.map(list(), fn {_label, iana} -> iana end)
  end

  def valid?(timezone) do
    timezone in Map.values(@us_timezones)
  end

  # Accept both the picker's historical spelling and the browser's IANA name.
  def age_tag_zones, do: ["Pacific/Honolulu" | iana_names()]

  def for_age_tags(timezone) do
    if timezone in age_tag_zones(), do: timezone, else: @pacific_timezone
  end

  def clock_zone("America/Honolulu"), do: "Pacific/Honolulu"
  def clock_zone(timezone), do: timezone

  # Leave unsupported zones unset rather than recording Eastern as a choice.
  def detect_from_browser("Pacific/Honolulu"), do: "America/Honolulu"
  def detect_from_browser(timezone), do: if(valid?(timezone), do: timezone)
end
