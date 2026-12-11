defmodule Qlarius.YouData.MeFiles.MeFile do
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Qlarius.Accounts.User
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.Sponster.{AdEvent, Offer}
  alias Qlarius.Wallets.LedgerHeader
  alias Qlarius.Repo
  alias Qlarius.Sponster.Campaigns.CampaignFilters

  @type t :: %__MODULE__{}

  @primary_key {:id, :id, autogenerate: true}
  @timestamps_opts [type: :naive_datetime, inserted_at: :created_at, updated_at: :updated_at]

  schema "me_files" do
    field :display_name, :string
    field :date_of_birth, :date
    field :sponster_token, :string
    field :split_amount, :integer, default: 50
    field :referral_code, :string
    field :strong_start_status, :string, default: "active"
    field :strong_start_completed_at, :naive_datetime
    field :strong_start_data, :map, default: %{}
    field :split_reminder_dismissed_at, :utc_datetime
    field :split_reminder_shown_count, :integer, default: 0
    field :tag_display_mode, :string, default: "tag"
    field :credit_allowance, :decimal, default: Decimal.new("0.00")
    field :throttle_ad_count, :integer, default: 3
    field :throttle_days, :integer, default: 7
    field :next_activation_check_at, :naive_datetime
    field :qai_chat_fleet_after_hours, :integer, default: 24
    field :qai_messages_fleet_after_days, :integer, default: 14

    belongs_to :user, User
    has_one :ledger_header, LedgerHeader
    has_one :qai_messaging_connection, Qlarius.Qai.Messaging.Connection
    has_many :qai_sessions, Qlarius.Qai.Session
    has_many :notification_preferences, Qlarius.Notifications.Preference
    has_many :me_file_tags, MeFileTag
    has_many :traits, through: [:me_file_tags, :trait]
    has_many :ad_events, AdEvent
    has_many :offers, Offer

    timestamps()
  end

  def changeset(me_file, attrs) do
    me_file
    |> cast(attrs, [
      :display_name,
      :date_of_birth,
      :sponster_token,
      :split_amount,
      :referral_code,
      :user_id,
      :strong_start_status,
      :strong_start_completed_at,
      :strong_start_data,
      :split_reminder_dismissed_at,
      :split_reminder_shown_count,
      :tag_display_mode,
      :credit_allowance,
      :throttle_ad_count,
      :throttle_days,
      :qai_chat_fleet_after_hours,
      :qai_messages_fleet_after_days
    ])
    |> validate_required([:user_id])
    |> validate_throttle()
    |> validate_qai_preferences()
    |> validate_number(:split_amount, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    |> validate_inclusion(:strong_start_status, ["active", "completed", "skipped", "dismissed"])
    |> validate_inclusion(:tag_display_mode, ~w(tag list))
    |> validate_number(:credit_allowance, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:user_id)
  end

  def qai_preferences_changeset(me_file, attrs) do
    me_file
    |> cast(attrs, [:qai_chat_fleet_after_hours, :qai_messages_fleet_after_days])
    |> validate_qai_preferences()
  end

  defp validate_qai_preferences(changeset) do
    changeset
    |> validate_number(:qai_chat_fleet_after_hours,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 720
    )
    |> validate_number(:qai_messages_fleet_after_days,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 90
    )
  end

  def throttle_changeset(me_file, attrs) do
    me_file
    |> cast(attrs, [:throttle_ad_count, :throttle_days])
    |> validate_throttle()
    |> maybe_mark_activation_check_due()
  end

  defp maybe_mark_activation_check_due(changeset) do
    if Map.has_key?(changeset.changes, :throttle_ad_count) or
         Map.has_key?(changeset.changes, :throttle_days) do
      put_change(
        changeset,
        :next_activation_check_at,
        NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      )
    else
      changeset
    end
  end

  # Days of 0 turns off the completed-ad window; only the current-offer cap applies.
  defp validate_throttle(changeset) do
    changeset
    |> validate_required([:throttle_ad_count, :throttle_days])
    |> validate_number(:throttle_ad_count,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 1000
    )
    |> validate_number(:throttle_days, greater_than_or_equal_to: 0, less_than_or_equal_to: 365)
  end

  @doc """
  Throttle values copied onto a new MeFile. Proxies use the PROXY_* globals.
  """
  def default_throttle(proxy?) do
    if proxy? do
      %{
        throttle_ad_count: Qlarius.System.get_global_variable_int("PROXY_THROTTLE_AD_COUNT", 25),
        throttle_days: Qlarius.System.get_global_variable_int("PROXY_THROTTLE_DAYS", 0)
      }
    else
      %{
        throttle_ad_count: Qlarius.System.get_global_variable_int("THROTTLE_AD_COUNT", 3),
        throttle_days: Qlarius.System.get_global_variable_int("THROTTLE_DAYS", 7)
      }
    end
  end

  # def display_name_dynamic(me_file) do
  #   me_file = LegacyRepo.preload(me_file, :user)

  #   cond do
  #     me_file.user && me_file.user.username ->
  #       "#{me_file.user.username} (username)"
  #     me_file.display_name && String.length(me_file.display_name) > 0 ->
  #       "#{me_file.display_name} (mf_display)"
  #     true ->
  #       "#{me_file.id} (mf_id)"
  #   end
  # end

  # def age(me_file) do
  #   if me_file.date_of_birth do
  #     now = DateTime.utc_now()
  #     birth_datetime = DateTime.new!(me_file.date_of_birth, ~T[00:00:00])
  #     trunc(DateTime.diff(now, birth_datetime) / (365.25 * 24 * 60 * 60))
  #   end
  # end

  def home_zip(nil), do: "NO ZIP"

  def home_zip(me_file) do
    query =
      from(t in Trait,
        join: mt in MeFileTag,
        on: mt.trait_id == t.id,
        where: mt.me_file_id == ^me_file.id and t.parent_trait_id == 4,
        limit: 1,
        select: t.trait_name
      )

    case Repo.one(query) do
      nil -> "NO ZIP"
      zip -> zip
    end
  end

  def tag_count(nil), do: 0

  def tag_count(me_file) do
    # add 1 for birthdate
    query =
      from(mt in MeFileTag,
        where: mt.me_file_id == ^me_file.id,
        select: count(mt.id)
      )

    Repo.one(query) + 1
  end

  def trait_tag_count(nil), do: 0

  def trait_tag_count(me_file) do
    # Same parents the MeFile page lists. A tag whose category row is gone
    # is not shown, so it is not counted. Birthdate is not a trait; the page
    # adds that proxy when a date of birth is on file.
    parents =
      from(t in Trait,
        join: mt in MeFileTag,
        on: mt.trait_id == t.id,
        join: _category in assoc(t, :trait_category),
        where: mt.me_file_id == ^me_file.id,
        select: count(fragment("DISTINCT COALESCE(?, ?)", t.parent_trait_id, t.id))
      )
      |> Repo.one()

    parents + if(me_file.date_of_birth, do: 1, else: 0)
  end

  def ad_offer_count(nil), do: 0

  def ad_offer_count(me_file) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      where: o.me_file_id == ^me_file.id and o.is_current == true
    )
    |> CampaignFilters.live_now(now)
    |> Repo.aggregate(:count)
  end

  def three_tap_ad_offer_count(nil), do: 0

  def three_tap_ad_offer_count(me_file) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      join: mr in assoc(o, :media_run),
      join: mp in assoc(mr, :media_piece),
      where: o.me_file_id == ^me_file.id and o.is_current == true and mp.media_piece_type_id == 1
    )
    |> CampaignFilters.live_now(now)
    |> Repo.aggregate(:count)
  end

  def video_ad_offer_count(nil), do: 0

  def video_ad_offer_count(me_file) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    from(o in Offer,
      join: c in assoc(o, :campaign),
      as: :campaign,
      join: mr in assoc(o, :media_run),
      join: mp in assoc(mr, :media_piece),
      where: o.me_file_id == ^me_file.id and o.is_current == true and mp.media_piece_type_id == 2
    )
    |> CampaignFilters.live_now(now)
    |> Repo.aggregate(:count)
  end

  # def birthday_tag(me_file) do
  #   %{
  #     tag_id: nil,
  #     trait_name: "Birthdate",
  #     tag_value: if(me_file.date_of_birth, do: Calendar.strftime(me_file.date_of_birth, "%b %d, %Y")),
  #     trait_category_id: 1,
  #     trait_display_order: 1
  #   }
  # end

  # def current_offers(me_file) do
  #   from(o in assoc(me_file, :offers),
  #     where: o.is_current == true,
  #     order_by: [desc: o.offer_amt])
  #   |> LegacyRepo.all()
  # end

  # def non_current_offers(me_file) do
  #   from(o in assoc(me_file, :offers),
  #     where: o.is_current == false,
  #     order_by: [desc: o.offer_amt])
  #   |> LegacyRepo.all()
  # end

  def update_me_file_split_amount(%__MODULE__{} = me_file, split_amount)
      when is_integer(split_amount) do
    me_file
    |> Ecto.Changeset.change(split_amount: split_amount)
    |> Repo.update()
  end

  # `force_change` because callers pass the MeFile loaded at mount: after
  # tag -> list -> tag, a plain `change/2` against that stale struct sees no
  # change and silently skips the write.
  def update_tag_display_mode(%__MODULE__{} = me_file, mode) when mode in ~w(tag list) do
    me_file
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.force_change(:tag_display_mode, mode)
    |> Repo.update()
  end

  @doc """
  Returns true if the split reminder should be shown (not dismissed, shown fewer than 3 times).
  """
  def should_show_split_reminder?(nil), do: false

  def should_show_split_reminder?(me_file) do
    is_nil(me_file.split_reminder_dismissed_at) &&
      (me_file.split_reminder_shown_count || 0) < 3
  end

  def increment_split_reminder_shown(%__MODULE__{} = me_file) do
    count = (me_file.split_reminder_shown_count || 0) + 1

    me_file
    |> Ecto.Changeset.change(split_reminder_shown_count: count)
    |> Repo.update()
  end

  def dismiss_split_reminder_forever(%__MODULE__{} = me_file) do
    dismissed_at = DateTime.utc_now() |> DateTime.truncate(:second)

    me_file
    |> Ecto.Changeset.change(split_reminder_dismissed_at: dismissed_at)
    |> Repo.update()
  end
end
