defmodule Qlarius.Accounts.UserAcknowledgement do
  use Ecto.Schema

  schema "user_acknowledgements" do
    belongs_to :user, Qlarius.Accounts.User
    belongs_to :me_file, Qlarius.YouData.MeFiles.MeFile
    field :kind, :string
    field :version, :string
    field :privacy_policy_version, :string
    field :terms_version, :string
    field :screen, :string
    field :ip, :string
    field :user_agent, :string
    field :acknowledged_at, :utc_datetime_usec
  end
end
