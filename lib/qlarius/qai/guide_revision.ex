defmodule Qlarius.Qai.GuideRevision do
  use Ecto.Schema
  import Ecto.Changeset

  @actions ~w(created updated deleted synced)

  schema "qai_guide_revisions" do
    belongs_to :qai_guide, Qlarius.Qai.Guide
    field :slug, :string
    field :action, :string
    field :actor_type, :string, default: "system"
    field :actor_user_id, :integer
    field :changed_fields, {:array, :string}, default: []
    field :previous_snapshot, :map
    field :new_snapshot, :map
    field :inserted_at, :utc_datetime
  end

  def changeset(revision, attrs) do
    revision
    |> cast(attrs, [
      :qai_guide_id,
      :slug,
      :action,
      :actor_type,
      :actor_user_id,
      :changed_fields,
      :previous_snapshot,
      :new_snapshot,
      :inserted_at
    ])
    |> validate_required([:slug, :action, :actor_type, :inserted_at])
    |> validate_inclusion(:action, @actions)
  end
end
