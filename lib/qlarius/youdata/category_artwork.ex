defmodule Qlarius.YouData.CategoryArtwork do
  @moduledoc """
  Artwork for trait categories, stored in the database per theme.

  Uploads are checked from their own bytes, never from the file name or the
  content type the client sent.
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.YouData.Traits.{TraitCategory, TraitCategoryArtwork}

  @themes ~w(light dark)
  @max_bytes 512 * 1024
  @min_side 96
  @max_side 1024

  def themes, do: @themes
  def max_bytes, do: @max_bytes
  def side_limits, do: {@min_side, @max_side}

  @doc "Image URLs by category id and theme. Never loads image bytes."
  def urls(category_ids) do
    from(a in TraitCategoryArtwork,
      where: a.trait_category_id in ^category_ids,
      select: {a.trait_category_id, a.theme, a.version}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), fn {id, theme, version} -> {theme, url(id, theme, version)} end)
    |> Map.new(fn {id, themes} -> {id, Map.new(themes)} end)
  end

  def url(%TraitCategoryArtwork{} = art), do: url(art.trait_category_id, art.theme, art.version)

  def url(category_id, theme, version),
    do: "/tag-category-artwork/#{category_id}/#{theme}/#{version}"

  @doc "Bytes for one version. A replaced version is gone, so its URL is a 404."
  def fetch(category_id, theme, version) when theme in @themes do
    from(a in TraitCategoryArtwork,
      where: a.trait_category_id == ^category_id and a.theme == ^theme and a.version == ^version,
      select: %{content_type: a.content_type, data: a.data}
    )
    |> Repo.one()
  end

  def fetch(_category_id, _theme, _version), do: nil

  def list(category_id) do
    Repo.all(
      from a in TraitCategoryArtwork,
        where: a.trait_category_id == ^category_id,
        order_by: a.theme
    )
  end

  @doc "Adds or replaces the artwork for one theme."
  def put(%TraitCategory{id: category_id}, theme, bytes)
      when theme in @themes and is_binary(bytes) do
    with {:ok, image} <- inspect_image(bytes) do
      Repo.insert(
        %TraitCategoryArtwork{
          trait_category_id: category_id,
          theme: theme,
          content_type: image.content_type,
          width: image.width,
          height: image.height,
          byte_size: byte_size(bytes),
          version: version(bytes),
          data: bytes
        },
        on_conflict:
          {:replace, [:content_type, :width, :height, :byte_size, :version, :data, :updated_at]},
        conflict_target: [:trait_category_id, :theme],
        returning: [:id, :inserted_at]
      )
    end
  end

  def put(_category, _theme, _bytes), do: {:error, "theme must be light or dark"}

  def delete(category_id, theme) do
    {count, _} =
      Repo.delete_all(
        from a in TraitCategoryArtwork,
          where: a.trait_category_id == ^category_id and a.theme == ^theme
      )

    if count == 1, do: :ok, else: {:error, :not_found}
  end

  @doc "Type and size read from PNG or WebP bytes."
  def inspect_image(bytes) when byte_size(bytes) > @max_bytes,
    do: {:error, "image must be #{div(@max_bytes, 1024)} KB or smaller"}

  def inspect_image(bytes) do
    with {:ok, image} <- dimensions(bytes) do
      cond do
        image.width != image.height ->
          {:error, "image must be square"}

        image.width not in @min_side..@max_side ->
          {:error, "image must be #{@min_side} to #{@max_side} px on each side"}

        true ->
          {:ok, image}
      end
    end
  end

  # Both formats carry transparency, which the art needs to sit on either theme.
  defp dimensions(
         <<0x89, "PNG\r\n", 0x1A, "\n", 13::32, "IHDR", width::32, height::32, _::binary>> = bytes
       ) do
    if String.ends_with?(bytes, <<0::32, "IEND", 0xAE, 0x42, 0x60, 0x82>>),
      do: {:ok, %{content_type: "image/png", width: width, height: height}},
      else: {:error, "image file is incomplete"}
  end

  defp dimensions(<<"RIFF", size::little-32, "WEBP", chunk::binary>> = bytes)
       when byte_size(bytes) >= size + 8,
       do: webp_dimensions(chunk)

  defp dimensions(_bytes), do: {:error, "image must be a PNG or WebP file"}

  defp webp_dimensions(
         <<"VP8X", _size::32, _flags::32, width::little-24, height::little-24, _::binary>>
       ),
       do: webp(width + 1, height + 1)

  defp webp_dimensions(<<"VP8L", _size::32, 0x2F, bits::little-32, _::binary>>) do
    <<_::4, height::14, width::14>> = <<bits::32>>
    webp(width + 1, height + 1)
  end

  defp webp_dimensions(
         <<"VP8 ", _size::32, _frame::24, 0x9D, 0x01, 0x2A, width::little-16, height::little-16,
           _::binary>>
       ),
       do: webp(rem(width, 16_384), rem(height, 16_384))

  defp webp_dimensions(_chunk), do: {:error, "image must be a PNG or WebP file"}

  defp webp(width, height),
    do: {:ok, %{content_type: "image/webp", width: width, height: height}}

  defp version(bytes) do
    :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower) |> binary_part(0, 16)
  end
end
