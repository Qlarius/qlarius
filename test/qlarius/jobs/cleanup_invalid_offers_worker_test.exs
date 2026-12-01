defmodule Qlarius.Jobs.CleanupInvalidOffersWorkerTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.AdCategoryFixtures
  alias Qlarius.Jobs.CleanupInvalidOffersWorker
  alias Qlarius.Repo
  alias Qlarius.Sponster.AdEvent

  alias Qlarius.Sponster.Campaigns.{
    Campaign,
    MediaRun,
    MediaSequence,
    Target,
    TargetBand,
    TargetPopulation
  }

  alias Qlarius.Sponster.Offer
  alias Qlarius.YouData.MeFiles.MeFile

  setup do
    marketer = AdCategoryFixtures.marketer_fixture()
    piece = AdCategoryFixtures.media_piece_fixture(AdCategoryFixtures.row_fixture(), marketer)

    sequence =
      %MediaSequence{}
      |> MediaSequence.changeset(%{title: "Seq", marketer_id: marketer.id})
      |> Repo.insert!()

    media_run = media_run!(marketer, piece, sequence, %{frequency: 2})

    target =
      %Target{}
      |> Target.changeset(%{title: "Target", marketer_id: marketer.id})
      |> Repo.insert!()

    band =
      %TargetBand{}
      |> TargetBand.changeset(%{target_id: target.id, is_bullseye: "1"})
      |> Repo.insert!()

    %{
      marketer: marketer,
      piece: piece,
      sequence: sequence,
      media_run: media_run,
      target: target,
      band: band
    }
  end

  test "deletes offers for a deactivated campaign and leaves a live campaign", ctx do
    stopped = campaign!(ctx, deactivated_at: hours_ago(1))
    live = campaign!(ctx, [])
    stopped_offer = offer!(ctx, stopped, me_file!(), ctx.media_run)
    live_offer = offer!(ctx, live, me_file!(), ctx.media_run)
    population!(ctx.band, live_offer.me_file_id)
    population!(ctx.band, stopped_offer.me_file_id)

    assert :ok = CleanupInvalidOffersWorker.perform(%Oban.Job{args: %{}})

    refute Repo.get(Offer, stopped_offer.id)
    assert Repo.get(Offer, live_offer.id)
  end

  test "deletes an offer whose target population is gone and leaves one that still has it",
       ctx do
    campaign = campaign!(ctx, [])
    orphan = offer!(ctx, campaign, me_file!(), ctx.media_run)
    kept = offer!(ctx, campaign, me_file!(), ctx.media_run)
    population!(ctx.band, kept.me_file_id)

    assert :ok = CleanupInvalidOffersWorker.perform(%Oban.Job{args: %{}})

    refute Repo.get(Offer, orphan.id)
    assert Repo.get(Offer, kept.id)
  end

  test "deletes an offer once completed events reach the media run frequency", ctx do
    campaign = campaign!(ctx, [])
    finished = offer!(ctx, campaign, me_file!(), ctx.media_run)
    under = offer!(ctx, campaign, me_file!(), ctx.media_run)
    open_run = media_run!(ctx.marketer, ctx.piece, ctx.sequence, %{frequency: nil})
    open = offer!(ctx, campaign, me_file!(), open_run)

    for offer <- [finished, under, open], do: population!(ctx.band, offer.me_file_id)

    complete_event!(ctx, finished)
    complete_event!(ctx, finished)
    complete_event!(ctx, under)
    complete_event!(ctx, under, %{is_offer_complete: false})
    complete_event!(ctx, open)
    complete_event!(ctx, open)

    assert :ok = CleanupInvalidOffersWorker.perform(%Oban.Job{args: %{}})

    refute Repo.get(Offer, finished.id)
    assert Repo.get(Offer, under.id)
    assert Repo.get(Offer, open.id)
  end

  defp media_run!(marketer, piece, sequence, attrs) do
    %MediaRun{}
    |> MediaRun.changeset(
      Map.merge(
        %{
          marketer_id: marketer.id,
          media_piece_id: piece.id,
          media_sequence_id: sequence.id,
          frequency_buffer_hours: 24,
          maximum_banner_count: 3,
          banner_retry_buffer_hours: 10,
          is_active: true,
          sequence_start_phase: 1,
          sequence_end_phase: 2
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp campaign!(ctx, opts) do
    %Campaign{}
    |> Campaign.changeset(%{
      marketer_id: ctx.marketer.id,
      title: "Campaign #{System.unique_integer([:positive])}",
      target_id: ctx.target.id,
      media_sequence_id: ctx.sequence.id,
      start_date: hours_ago(72)
    })
    |> Ecto.Changeset.change(Map.new(opts))
    |> Repo.insert!()
  end

  defp offer!(ctx, campaign, me_file, media_run) do
    %Offer{}
    |> Offer.changeset(%{
      campaign_id: campaign.id,
      me_file_id: me_file.id,
      media_run_id: media_run.id,
      media_piece_id: ctx.piece.id,
      target_band_id: ctx.band.id,
      offer_amt: Decimal.new("0.21"),
      marketer_cost_amt: Decimal.new("0.30"),
      is_payable: true,
      is_throttled: false,
      is_jobbed: false,
      matching_tags_snapshot: %{},
      ad_phase_count_to_complete: 2,
      pending_until: hours_ago(24),
      is_current: true
    })
    |> Repo.insert!()
  end

  defp population!(band, me_file_id) do
    %TargetPopulation{}
    |> TargetPopulation.changeset(%{
      target_band_id: band.id,
      me_file_id: me_file_id,
      matching_tags_snapshot: %{}
    })
    |> Repo.insert!()
  end

  defp complete_event!(ctx, offer, attrs \\ %{}) do
    %AdEvent{}
    |> AdEvent.changeset(
      Map.merge(
        %{
          offer_bid_amt: Decimal.new("0.21"),
          is_throttled: false,
          is_offer_complete: true,
          ip_address: "127.0.0.1",
          url: "https://example.test/ad",
          offer_id: offer.id,
          me_file_id: offer.me_file_id,
          campaign_id: offer.campaign_id,
          media_run_id: offer.media_run_id,
          media_piece_id: ctx.piece.id,
          media_piece_phase_id: 1,
          target_band_id: ctx.band.id,
          is_payable: true,
          offer_marketer_cost_amt: Decimal.new("0.30"),
          event_marketer_cost_amt: Decimal.new("0.30"),
          event_me_file_collect_amt: Decimal.new("0.21"),
          event_sponster_collect_amt: Decimal.new("0.09"),
          matching_tags_snapshot: %{}
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp me_file!, do: Repo.insert!(%MeFile{})

  defp hours_ago(hours) do
    NaiveDateTime.utc_now()
    |> NaiveDateTime.add(-hours * 3600, :second)
    |> NaiveDateTime.truncate(:second)
  end
end
