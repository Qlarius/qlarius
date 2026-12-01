defmodule Qlarius.AdminApi.Cosmetic do
  @moduledoc """
  Title and description edits that leave membership, bands, and ownership alone.
  """

  alias Qlarius.AdminApi.Idempotent
  alias Qlarius.YouData.TraitAudit

  @fields ~w(title description)
  @max_title 255

  @doc """
  Decide a cosmetic write.

  `params` may include `title`, `description`, and `dry_run`. Any other key
  except the route `id` is refused. A sent title is trimmed, required, and at
  most 255 characters. Nothing is written here.
  """
  def change(record, params, opts) do
    with :ok <- only_cosmetic(params),
         {:ok, attrs} <- cast(params) do
      differences = Idempotent.differences(record, attrs, @fields)

      {:ok,
       %{
         result: if(opts[:dry_run], do: "would_update", else: "updated"),
         differences: differences,
         attrs: if(opts[:dry_run], do: %{}, else: Map.take(attrs, Map.keys(differences)))
       }}
    end
  end

  def audit(_action, _id, differences) when differences == %{}, do: :ok

  def audit(action, id, differences) do
    before_map =
      differences
      |> Map.new(fn {field, %{"current" => current}} -> {field, current} end)
      |> Map.put("id", id)

    after_map =
      differences
      |> Map.new(fn {field, %{"requested" => requested}} -> {field, requested} end)
      |> Map.put("id", id)

    TraitAudit.record_cosmetic(action, before_map, after_map)
  end

  defp only_cosmetic(params) do
    extra =
      params
      |> Map.drop(["id", "dry_run"])
      |> Map.keys()
      |> Enum.reject(&(&1 in @fields))
      |> Enum.sort()

    if extra == [] do
      :ok
    else
      {:error, {:unexpected_fields, extra}}
    end
  end

  defp cast(params) do
    attrs = Map.take(params, @fields)

    if attrs == %{} do
      {:error, :cosmetic_fields_required}
    else
      Enum.reduce_while(attrs, {:ok, %{}}, fn
        {"title", value}, {:ok, acc} ->
          case title(value) do
            {:ok, title} -> {:cont, {:ok, Map.put(acc, "title", title)}}
            {:error, reason} -> {:halt, {:error, reason}}
          end

        {"description", value}, {:ok, acc} ->
          case description(value) do
            {:ok, description} -> {:cont, {:ok, Map.put(acc, "description", description)}}
            :invalid -> {:halt, {:error, :invalid_description}}
          end
      end)
    end
  end

  defp title(value) when is_binary(value) do
    case String.trim(value) do
      "" ->
        {:error, :title_required}

      title ->
        if String.length(title) > @max_title, do: {:error, :title_too_long}, else: {:ok, title}
    end
  end

  defp title(_), do: {:error, :title_required}

  defp description(nil), do: {:ok, nil}

  defp description(value) when is_binary(value) do
    case String.trim(value) do
      "" -> {:ok, nil}
      text -> {:ok, text}
    end
  end

  defp description(_), do: :invalid
end
