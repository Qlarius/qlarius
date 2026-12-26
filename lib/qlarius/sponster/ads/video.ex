defmodule Qlarius.Sponster.Ads.Video do
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent
  alias Qlarius.Sponster.Ads.CollectGuard
  alias Qlarius.Sponster.Ads.MediaPiecePhase
  alias Qlarius.Sponster.Ads.PublisherCredit
  alias Qlarius.Sponster.Ads.Rates
  alias Qlarius.Wallets
  alias Qlarius.Jobs.HandleOfferCompletionWorker

  def create_video_ad_event(offer, recipient \\ nil, split_amount \\ 0, ip \\ "0.0.0.0") do
    case Repo.transaction(fn ->
           locked_offer =
             offer.id
             |> CollectGuard.lock_offer!()
             |> Repo.preload(media_run: [media_piece: :media_piece_type])

           case CollectGuard.existing_full_funnel_event(locked_offer.id) do
             %AdEvent{} = existing ->
               {:reuse, existing}

             nil ->
               CollectGuard.check_live_eligibility!(locked_offer)

               case insert_and_bill_video(locked_offer, recipient, split_amount, ip) do
                 {:ok, ad_event} -> {:created, ad_event}
                 {:error, reason} -> Repo.rollback(reason)
               end
           end
         end) do
      {:ok, {:reuse, ad_event}} ->
        {:ok, ad_event}

      {:ok, {:created, ad_event}} ->
        enqueue_completion_worker(ad_event)
        Qlarius.Accounts.SignupEvents.task_completed("drawer", "ad-#{ad_event.id}")
        {:ok, ad_event}

      {:error, %Ecto.Changeset{} = changeset} ->
        reuse_full_funnel_on_conflict(offer.id, changeset)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp insert_and_bill_video(offer, recipient, split_amount, ip) do
    media_run = offer.media_run
    media_piece_type = media_run.media_piece.media_piece_type

    # Get the phase for video ads (media_piece_type_id: 2, phase: 1)
    phase = Repo.get_by!(MediaPiecePhase, media_piece_type_id: 2, phase: 1)

    offer_amt = offer.offer_amt || Decimal.new("0.00")

    # Use database pricing values
    base_fee = media_piece_type.base_fee
    # Convert markup_multiplier (1.5) to sponster markup percent (0.5)
    # Formula: sponster_cut = base_fee + (offer_amt × (markup_multiplier - 1))
    markup_percent = Decimal.sub(media_piece_type.markup_multiplier, Decimal.new("1.0"))

    sponster_cut = Decimal.add(base_fee, Decimal.mult(offer_amt, markup_percent))
    marketer_cost = Decimal.add(offer_amt, sponster_cut)

    ad_event_attrs = %{
      offer_id: offer.id,
      me_file_id: offer.me_file_id,
      offer_bid_amt: offer.offer_amt,
      is_throttled: offer.is_throttled,
      media_piece_id: media_run.media_piece_id,
      media_piece_phase_id: phase.id,
      media_run_id: media_run.id,
      campaign_id: offer.campaign_id,
      target_band_id: offer.target_band_id,
      is_payable: offer.is_payable,
      offer_marketer_cost_amt: marketer_cost,
      event_marketer_cost_amt: marketer_cost,
      event_me_file_collect_amt: offer_amt,
      event_sponster_collect_amt: sponster_cut,
      is_offer_complete: true,
      completion_kind: "full_funnel",
      matching_tags_snapshot: offer.matching_tags_snapshot,
      ip_address: ip,
      url: "video://watched"
    }

    # Video publisher credit comes out of Sponster's keep. If the keep is
    # smaller than the configured credit, cap it so the keep never goes negative.
    sponster_to_recipient_amt =
      cap_sponster_to_recipient_amt(
        Rates.video_publisher_credit_amt(),
        ad_event_attrs.event_sponster_collect_amt
      )

    ad_event_attrs =
      PublisherCredit.apply(
        ad_event_attrs,
        recipient,
        split_amount,
        sponster_to_recipient_amt,
        PublisherCredit.share_of(ad_event_attrs.event_me_file_collect_amt, split_amount)
      )

    case Repo.insert(AdEvent.changeset(%AdEvent{}, ad_event_attrs)) do
      {:ok, ad_event} ->
        case Wallets.update_ledgers_from_ad_event(ad_event) do
          {:ok, _} -> {:ok, ad_event}
          {:error, error} -> {:error, error}
        end

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp reuse_full_funnel_on_conflict(offer_id, changeset) do
    if CollectGuard.full_funnel_conflict?(changeset) do
      case CollectGuard.existing_full_funnel_event(offer_id) do
        %AdEvent{} = existing -> {:ok, existing}
        nil -> {:error, changeset}
      end
    else
      {:error, changeset}
    end
  end

  defp enqueue_completion_worker(ad_event) do
    require Logger

    Logger.info(
      "📹 Video ad_event created, enqueueing HandleOfferCompletionWorker for offer #{ad_event.offer_id}"
    )

    create_referral_click_if_applicable(ad_event)

    case HandleOfferCompletionWorker.new(%{
           offer_id: ad_event.offer_id,
           completed_at: NaiveDateTime.to_iso8601(ad_event.created_at)
         })
         |> Oban.insert() do
      {:ok, job} ->
        Logger.info("✅ HandleOfferCompletionWorker job enqueued successfully: #{job.id}")
        :ok

      {:error, changeset} ->
        Logger.error("❌ Failed to enqueue HandleOfferCompletionWorker: #{inspect(changeset)}")
        :ok
    end
  end

  defp cap_sponster_to_recipient_amt(%Decimal{} = desired, %Decimal{} = keep) do
    zero = Decimal.new("0.00")

    cond do
      Decimal.compare(keep, zero) != :gt ->
        zero

      Decimal.compare(desired, keep) == :gt ->
        keep

      true ->
        desired
    end
  end

  defp create_referral_click_if_applicable(ad_event) do
    case Qlarius.Referrals.get_referral_by_me_file(ad_event.me_file_id) do
      nil ->
        :no_referral

      referral ->
        if DateTime.compare(referral.expires_at, DateTime.utc_now()) == :gt &&
             referral.status == "active" do
          Qlarius.Referrals.create_referral_click(referral.id, ad_event.id)
        else
          :expired_or_inactive
        end
    end
  end

  @doc """
  Calculate the total collected and given amounts for a video offer.
  Queries all ad_events for this offer_id and me_file_id (though typically only one).
  Returns {me_file_collect_total, recipient_collect_total}.
  """
  def calculate_offer_totals(offer_id, me_file_id, recipient \\ nil) do
    import Ecto.Query

    query =
      from(ad_event in AdEvent,
        where: ad_event.offer_id == ^offer_id and ad_event.me_file_id == ^me_file_id
      )

    ad_events = Repo.all(query)

    me_file_collect_total =
      Enum.reduce(ad_events, Decimal.new("0.00"), fn event, acc ->
        Decimal.add(acc, event.event_me_file_collect_amt || Decimal.new("0.00"))
      end)

    recipient_collect_total =
      if recipient do
        Enum.reduce(ad_events, Decimal.new("0.00"), fn event, acc ->
          Decimal.add(acc, event.event_recipient_collect_amt || Decimal.new("0.00"))
        end)
      else
        nil
      end

    {me_file_collect_total, recipient_collect_total}
  end
end
