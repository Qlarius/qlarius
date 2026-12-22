defmodule Qlarius.YouData.TagRecommendations.History do
  @moduledoc """
  Pacing for suggested tags: showings, "Maybe later", and "Not interested".
  """

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles.MeFileTagSuggestion
  alias Qlarius.YouData.Traits.Trait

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

  @doc "Not interested: hidden from every suggestion until restored."
  def not_interested(me_file_id, trait_id, channel, now \\ DateTime.utc_now())
      when channel in @channels do
    now = DateTime.truncate(now, :second)

    %MeFileTagSuggestion{
      me_file_id: me_file_id,
      trait_id: trait_id,
      not_interested_at: now,
      last_channel: channel
    }
    |> Repo.insert!(
      on_conflict: [set: [not_interested_at: now, last_channel: channel, updated_at: now]],
      conflict_target: [:me_file_id, :trait_id]
    )

    :ok
  end

  def restore(me_file_id, trait_id) do
    from(s in MeFileTagSuggestion,
      where: s.me_file_id == ^me_file_id and s.trait_id == ^trait_id
    )
    |> Repo.update_all(
      set: [
        not_interested_at: nil,
        snoozed_until: nil,
        snooze_count: 0,
        updated_at: DateTime.utc_now() |> DateTime.truncate(:second)
      ]
    )

    :ok
  end

  @doc "Tags marked Not interested, so the person can bring one back."
  def hidden(me_file_id) do
    from(s in MeFileTagSuggestion,
      join: t in Trait,
      on: t.id == s.trait_id,
      where: s.me_file_id == ^me_file_id and not is_nil(s.not_interested_at),
      where: t.is_active == true,
      order_by: [asc: t.trait_name],
      select: %{id: t.id, name: t.trait_name}
    )
    |> Repo.all()
  end
end
