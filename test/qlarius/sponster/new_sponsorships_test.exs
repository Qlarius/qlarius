defmodule Qlarius.Sponster.NewSponsorshipsTest do
  use Qlarius.DataCase, async: true

  import Ecto.Query
  import Qlarius.TargetingFixtures

  alias Qlarius.Sponster.NewSponsorships
  alias Qlarius.YouData.MeFiles.MeFileTag

  setup do
    answer = trait_fixture(parent_trait_fixture())
    owner = %{marketer_id: marketer_fixture().id}

    campaign =
      live_campaign_fixture(target_fixture(owner, [[trait_group_fixture(owner, [answer])]]))

    me_file = me_file_fixture()
    NewSponsorships.mark_seen(me_file.id, DateTime.add(DateTime.utc_now(), -1, :day))
    %{me_file: me_file, campaign: campaign, answer: answer}
  end

  test "the first check only sets a starting point", %{campaign: campaign} do
    me_file = me_file_fixture()
    offer_fixture(me_file, campaign)

    refute NewSponsorships.available?(me_file.id)
    refute NewSponsorships.available?(me_file.id)
  end

  test "a new current offer is news until Ads opens", ctx do
    refute NewSponsorships.available?(ctx.me_file.id)

    offer_fixture(ctx.me_file, ctx.campaign)
    assert NewSponsorships.available?(ctx.me_file.id)

    NewSponsorships.mark_seen(ctx.me_file.id, DateTime.add(DateTime.utc_now(), 1, :second))
    refute NewSponsorships.available?(ctx.me_file.id)
  end

  test "a pending offer, or one from an ended campaign, is not news", ctx do
    offer = offer_fixture(ctx.me_file, ctx.campaign, %{is_current: false})
    refute NewSponsorships.available?(ctx.me_file.id)

    offer |> Ecto.Changeset.change(is_current: true) |> Repo.update!()

    ctx.campaign.campaign
    |> Ecto.Changeset.change(deactivated_at: NaiveDateTime.utc_now(:second))
    |> Repo.update!()

    refute NewSponsorships.available?(ctx.me_file.id)
  end

  test "waits until tagging has been quiet for an hour", ctx do
    offer_fixture(ctx.me_file, ctx.campaign)
    tag_me_file!(ctx.me_file, [ctx.answer])

    set_edited = fn hours ->
      at = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -hours, :hour)

      Repo.update_all(from(t in MeFileTag, where: t.me_file_id == ^ctx.me_file.id),
        set: [modified_date: at]
      )
    end

    set_edited.(0)
    refute NewSponsorships.available?(ctx.me_file.id)

    set_edited.(2)
    assert NewSponsorships.available?(ctx.me_file.id)
  end
end
