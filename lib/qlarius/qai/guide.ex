defmodule Qlarius.Qai.Guide do
  use Ecto.Schema
  import Ecto.Changeset

  @audiences ~w(public qai_only)

  schema "qai_guides" do
    field :slug, :string
    field :title, :string
    field :summary, :string, default: ""
    field :body_markdown, :string
    field :audience, :string, default: "public"
    field :always_in_prompt, :boolean, default: false
    field :published, :boolean, default: true
    field :display_order, :integer, default: 100
    field :source_url, :string
    field :source_content_hash, :string
    field :last_synced_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def audiences, do: @audiences

  def changeset(guide, attrs) do
    guide
    |> cast(attrs, [
      :slug,
      :title,
      :summary,
      :body_markdown,
      :audience,
      :always_in_prompt,
      :published,
      :display_order,
      :source_url,
      :source_content_hash,
      :last_synced_at
    ])
    |> normalize_slug()
    |> validate_required([:slug, :title, :body_markdown, :audience])
    |> validate_inclusion(:audience, @audiences)
    |> validate_format(:slug, ~r/^[a-z0-9]+(?:-[a-z0-9]+)*$/,
      message: "must use lowercase letters, numbers, and hyphens only"
    )
    |> validate_length(:slug, min: 2, max: 80)
    |> validate_length(:title, min: 2, max: 140)
    |> validate_length(:summary, max: 320)
    |> unique_constraint(:slug)
  end

  def slugify(text) when is_binary(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/u, "-")
    |> String.trim("-")
    |> String.slice(0, 80)
  end

  def slugify(_), do: ""

  defp normalize_slug(changeset) do
    case get_change(changeset, :slug) do
      nil ->
        if is_nil(changeset.data.slug) or changeset.data.slug == "" do
          case get_change(changeset, :title) do
            title when is_binary(title) and title != "" ->
              put_change(changeset, :slug, slugify(title))

            _ ->
              changeset
          end
        else
          changeset
        end

      slug when is_binary(slug) ->
        put_change(changeset, :slug, slugify(slug))

      _ ->
        changeset
    end
  end
end
