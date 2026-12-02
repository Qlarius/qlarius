defmodule Qlarius.Qai.Messaging.Connection do
  use Ecto.Schema
  import Ecto.Changeset

  alias Qlarius.YouData.MeFiles.MeFile

  @statuses ~w(active paused opted_out)
  @providers ~w(sendblue local)

  @type t :: %__MODULE__{}

  schema "qai_messaging_connections" do
    field :provider, :string, default: "sendblue"
    field :status, :string, default: "active"
    field :connected_at, :utc_datetime
    field :vcard_sent_at, :utc_datetime
    field :last_inbound_at, :utc_datetime
    field :last_outbound_at, :utc_datetime
    field :consecutive_unanswered_alerts, :integer, default: 0
    field :backoff_until, :utc_datetime
    field :paused_until, :utc_datetime
    field :pending_tag_proposal, :map
    field :onboarding_state, :map, default: %{}

    belongs_to :me_file, MeFile

    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses
  def providers, do: @providers

  def changeset(connection, attrs) do
    connection
    |> cast(attrs, [
      :me_file_id,
      :provider,
      :status,
      :connected_at,
      :vcard_sent_at,
      :last_inbound_at,
      :last_outbound_at,
      :consecutive_unanswered_alerts,
      :backoff_until,
      :paused_until,
      :pending_tag_proposal,
      :onboarding_state
    ])
    |> validate_required([:me_file_id, :provider, :status])
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:provider, @providers)
    |> validate_number(:consecutive_unanswered_alerts, greater_than_or_equal_to: 0)
    |> unique_constraint(:me_file_id)
    |> foreign_key_constraint(:me_file_id)
  end

  def active?(%__MODULE__{status: "active"}), do: true
  def active?(_), do: false
end
