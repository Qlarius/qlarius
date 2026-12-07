defmodule QlariusWeb.Widgets.EmbedQuery do
  @moduledoc """
  Query params an embedded widget keeps when it navigates inside the iframe.

  An explicit light or dark `force_theme` has to survive the trip to the play
  page and back, or the next page falls through to the stored theme. `host_url`
  and `sync_id` stay so the play page can still talk to the publisher page.
  """

  alias Qlarius.Widgets.Theme

  @keys ["force_theme", "host_url", "sync_id"]

  def from(params) when is_map(params) do
    params
    |> Map.take(@keys)
    |> Enum.filter(fn
      {"force_theme", value} -> Theme.explicit(value) != nil
      {_key, value} -> is_binary(value) and value != ""
    end)
    |> Map.new()
  end

  def append(path, params) when is_binary(path) do
    case from(params) do
      query when map_size(query) == 0 ->
        path

      query ->
        joiner = if String.contains?(path, "?"), do: "&", else: "?"
        path <> joiner <> URI.encode_query(query)
    end
  end
end
