defmodule Qlarius.Sponster.Ads.CollectGuard do
  @moduledoc false

  import Ecto.Query

  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Sponster.Offer
  alias Qlarius.Sponster.Offers

  def owned_by_me_file?(%Offer{me_file_id: offer_me_file_id}, me_file_id)
      when is_integer(offer_me_file_id) and is_integer(me_file_id) do
    offer_me_file_id == me_file_id
  end

  def owned_by_me_file?(_, _), do: false

  def lock_offer!(offer_id) when is_integer(offer_id) do
    Offer
    |> where([o], o.id == ^offer_id)
    |> lock("FOR UPDATE")
    |> Repo.one!()
  end

  def check_live_eligibility!(offer) do
    unless Offers.live_eligible?(offer), do: Repo.rollback(:offer_no_longer_eligible)
  end

  def existing_full_funnel_event(offer_id) when is_integer(offer_id) do
    from(ae in AdEvent,
      where: ae.offer_id == ^offer_id,
      where: ae.completion_kind == "full_funnel",
      order_by: [asc: ae.id],
      limit: 1
    )
    |> Repo.one()
  end

  def banner_collect_decision(offer, phase_1_id) do
    offer = Repo.preload(offer, :media_run)
    media_run = offer.media_run
    {count, last_at, last_event} = phase1_payable_stats(offer.id, phase_1_id)

    cond do
      is_nil(last_event) ->
        :allow

      is_integer(media_run && media_run.maximum_banner_count) and
          count >= media_run.maximum_banner_count ->
        {:reuse, last_event}

      within_retry_buffer?(last_at, media_run && media_run.banner_retry_buffer_hours) ->
        {:reuse, last_event}

      true ->
        :allow
    end
  end

  def full_funnel_conflict?(%Ecto.Changeset{} = changeset) do
    Enum.any?(changeset.errors, fn
      {:offer_id, {_, opts}} ->
        opts[:constraint] == :unique and
          opts[:constraint_name] == :ad_events_one_full_funnel_per_offer_idx

      _ ->
        false
    end)
  end

  defp phase1_payable_stats(offer_id, phase_1_id) do
    rows =
      from(ae in AdEvent,
        where: ae.offer_id == ^offer_id,
        where: ae.media_piece_phase_id == ^phase_1_id,
        where: ae.is_offer_complete == false,
        order_by: [desc: ae.created_at, desc: ae.id],
        select: {ae.created_at, ae}
      )
      |> Repo.all()

    case rows do
      [] -> {0, nil, nil}
      [{last_at, last_event} | _] = all -> {length(all), last_at, last_event}
    end
  end

  defp within_retry_buffer?(_last_at, retry_hours)
       when not is_integer(retry_hours) or retry_hours <= 0,
       do: false

  defp within_retry_buffer?(nil, _retry_hours), do: false

  defp within_retry_buffer?(%NaiveDateTime{} = last_at, retry_hours) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    pending_until =
      last_at
      |> NaiveDateTime.add(retry_hours * 3600, :second)
      |> NaiveDateTime.truncate(:second)

    NaiveDateTime.compare(pending_until, now) == :gt
  end
end
