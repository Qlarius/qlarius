defmodule Qlarius.YouData.TagRecommendations.History do
  @moduledoc """
  Pacing for suggested tags: showings, "Maybe later", and "Not interested".
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFileTagSuggestion

  @channels ~w(builder home ads qai)
  @first_snooze_days 7
  @second_snooze_days 30
  @long_snooze_days 90

  # A reload or a reconnect is the same showing.
  @same_showing_seconds 60 * 60

  def by_trait(me_file_id) do
    from(s in MeFileTagSuggestion, where: s.me_file_id == ^me_file_id)
    |> Repo.all()
    |> Map.new(&{&1.trait_id, &1})
  end

  def suppressed?(nil, _now), do: false
  def suppressed?(%MeFileTagSuggestion{not_interested_at: %DateTime{}}, _now), do: true

  def suppressed?(%MeFileTagSuggestion{snoozed_until: %DateTime{} = until}, now),
    do: DateTime.compare(now, until) == :lt

  def suppressed?(%MeFileTagSuggestion{}, _now), do: false

  @doc "Records suggestions the person could actually see, never a preload."
  def record_shown(me_file_id, trait_ids, channel, now \\ DateTime.utc_now())

  def record_shown(_me_file_id, [], _channel, _now), do: :ok

  def record_shown(me_file_id, trait_ids, channel, now) when channel in @channels do
    now = DateTime.truncate(now, :second)
    repeat_after = DateTime.add(now, -@same_showing_seconds, :second)

    rows =
      for trait_id <- Enum.uniq(trait_ids) do
        %{
          me_file_id: me_file_id,
          trait_id: trait_id,
          shown_count: 1,
          last_shown_at: now,
          last_channel: channel,
          inserted_at: now,
          updated_at: now
        }
      end

    on_conflict =
      from(s in MeFileTagSuggestion,
        where: is_nil(s.last_shown_at) or s.last_shown_at < ^repeat_after,
        update: [
          inc: [shown_count: 1],
          set: [last_shown_at: ^now, last_channel: ^channel, updated_at: ^now]
        ]
      )

    Repo.insert_all(MeFileTagSuggestion, rows,
      on_conflict: on_conflict,
      conflict_target: [:me_file_id, :trait_id]
    )

    :ok
  end

  @doc "Maybe later: hidden for 7 days, then 30, then 90 each time after."
  def snooze(me_file_id, trait_id, channel, now \\ DateTime.utc_now())
      when channel in @channels do
    now = DateTime.truncate(now, :second)
    first = DateTime.add(now, @first_snooze_days, :day)
    second = DateTime.add(now, @second_snooze_days, :day)
    long = DateTime.add(now, @long_snooze_days, :day)

    on_conflict =
      from(s in MeFileTagSuggestion,
        update: [
          inc: [snooze_count: 1],
          set: [
            snoozed_until:
              fragment(
                "CASE ? WHEN 0 THEN ?::timestamp WHEN 1 THEN ?::timestamp ELSE ?::timestamp END",
                s.snooze_count,
                ^first,
                ^second,
                ^long
              ),
            last_channel: ^channel,
            updated_at: ^now
          ]
        ]
      )

    %MeFileTagSuggestion{
      me_file_id: me_file_id,
      trait_id: trait_id,
      snooze_count: 1,
      snoozed_until: first,
      last_channel: channel
    }
    |> Repo.insert!(on_conflict: on_conflict, conflict_target: [:me_file_id, :trait_id])

    :ok
  end

  @doc """
  Not interested: no longer suggested, though the Index still lists it.
  `SecondChance` may bring it back once. A no after that, or one given to Qai,
  is for good.
  """
  def not_interested(me_file_id, trait_id, channel, now \\ DateTime.utc_now())
      when channel in @channels do
    now = DateTime.truncate(now, :second)
    for_good? = channel == "qai"

    on_conflict =
      from(s in MeFileTagSuggestion,
        update: [
          set: [
            not_interested_at: ^now,
            declined_for_good:
              fragment(
                "? OR ? IS NOT NULL OR ?",
                s.declined_for_good,
                s.returned_at,
                ^for_good?
              ),
            last_channel: ^channel,
            updated_at: ^now
          ]
        ]
      )

    %MeFileTagSuggestion{
      me_file_id: me_file_id,
      trait_id: trait_id,
      not_interested_at: now,
      declined_for_good: for_good?,
      last_channel: channel
    }
    |> Repo.insert!(on_conflict: on_conflict, conflict_target: [:me_file_id, :trait_id])

    :ok
  end

  @doc "Records that a tag marked Not interested was seen again."
  def record_return(me_file_id, trait_id, now \\ DateTime.utc_now()) do
    from(s in MeFileTagSuggestion,
      where: s.me_file_id == ^me_file_id and s.trait_id == ^trait_id,
      where: not is_nil(s.not_interested_at) and is_nil(s.returned_at)
    )
    |> Repo.update_all(set: [returned_at: DateTime.truncate(now, :second)])

    :ok
  end
end
