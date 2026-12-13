defmodule Qlarius.Accounts.SurfaceResumeTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Accounts.SignupIntent
  alias Qlarius.Accounts.SignupRollout
  alias Qlarius.Accounts.SurfaceDraft
  alias Qlarius.Wallets.Consumer

  test "a saved tip asks for confirmation and does not submit" do
    draft = SurfaceDraft.encode(:tip, 42, "1.50")
    assert SurfaceDraft.decode(draft) == {:tip, 42, Decimal.new("1.50")}

    step =
      SurfaceDraft.tip_step(%{
        allowed: Decimal.new("0.00"),
        requested: Decimal.new("1.50"),
        wallet: Decimal.new("2.00")
      })

    assert step.confirm?
    refute step.submitted?
    assert step.short?
    assert step.ads?
    assert Consumer.tip_notice_copy(%{authorized?: false, reason: :credit_not_allowed})
  end

  test "a drawer reopens only when ads exist and never collects on restore" do
    assert SurfaceDraft.decode(SurfaceDraft.encode(:drawer, 7)) == {:drawer, 7}

    open = SurfaceDraft.drawer_step(2, false)
    assert open.open_drawer?
    refute open.collect?

    empty = SurfaceDraft.drawer_step(0, true)
    refute empty.open_drawer?
    assert empty.fallback == :essentials

    publisher = SurfaceDraft.drawer_step(0, false)
    assert publisher.fallback == :publisher
  end

  test "a tiqit restore shows the owned piece or the price, and does not charge" do
    assert SurfaceDraft.decode(SurfaceDraft.encode(:tiqit, 9)) == {:tiqit, 9}

    owned = SurfaceDraft.tiqit_step(true)
    assert owned.open_owned?
    refute owned.charge?

    offer = SurfaceDraft.tiqit_step(false)
    assert offer.confirm?
    refute offer.charge?
  end

  test "gift and share restores never take payment, and a campaign does not replace the link" do
    assert SurfaceDraft.invitation_step(:active_gift) == %{payment?: false, step: :claim}
    assert SurfaceDraft.invitation_step(:active_share) == %{payment?: false, step: :show_access}
    assert SurfaceDraft.invitation_step(:redeemed).step == :reopen
    assert SurfaceDraft.invitation_step(:expired_share).step == :explain_expiry

    intent = %{
      "return_to" => "/tiqit/gift/local-token",
      "brand" => "sponster"
    }

    assert SignupIntent.destination(intent, ads_available: true, account: :new) ==
             "/tiqit/gift/local-token"
  end

  test "brand is an inbound parameter and the cohort switch stays off" do
    for {brand, path} <- [
          {"youdata", "/me_file"},
          {"sponster", "/ads"},
          {"tiqit", "/tiqit/arqade"},
          {"qlink", "/qlink/support"},
          {"qai", "/text/qai"}
        ] do
      intent = %{"brand" => brand}

      assert SignupIntent.destination(intent, account: :new, ads_available: true) == path
    end

    assert Application.get_env(:qlarius, :task_first_cohort) == :off
    assert SignupRollout.group(1) == "holdout"
    refute Application.get_env(:qlarius, :task_first_routing)
    assert SignupRollout.production_controls_off?()
  end

  test "a local holdout keeps today's routing off while a cohort seed can take it" do
    previous = Application.get_env(:qlarius, :task_first_cohort)
    previous_routing = Application.get_env(:qlarius, :task_first_routing)

    try do
      Application.put_env(:qlarius, :task_first_routing, true)
      Application.put_env(:qlarius, :task_first_cohort, :off)
      assert SignupRollout.routing_for?(1)
      assert SignupRollout.group(1) == "holdout"
      refute SignupRollout.production_controls_off?()

      Application.put_env(:qlarius, :task_first_cohort, :internal)
      assert SignupRollout.group(1) == "cohort"
      assert SignupRollout.routing_for?(1)
      assert SignupRollout.group(3) == "holdout"
      refute SignupRollout.routing_for?(3)
      refute SignupRollout.followup_for?(3)
    after
      Application.put_env(:qlarius, :task_first_cohort, previous)
      Application.put_env(:qlarius, :task_first_routing, previous_routing)
    end
  end
end
