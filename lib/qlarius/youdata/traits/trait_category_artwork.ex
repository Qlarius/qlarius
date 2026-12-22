defmodule Qlarius.YouData.Traits.TraitCategoryArtwork do
  @moduledoc """
  One theme's artwork for a trait category. The bytes stay out of ordinary
  loads: `data` is `load_in_query: false`, so only the image route selects it.
  """
  use Ecto.Schema

  schema "trait_category_artworks" do
    field :theme, :string
    field :content_type, :string
    field :width, :integer
    field :height, :integer
    field :byte_size, :integer
    field :version, :string
    field :data, :binary, load_in_query: false

    belongs_to :trait_category, Qlarius.YouData.Traits.TraitCategory

    timestamps(type: :utc_datetime)
  end
end
