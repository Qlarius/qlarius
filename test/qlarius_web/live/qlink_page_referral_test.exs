defmodule QlariusWeb.QlinkPageReferralTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Creators
  alias Qlarius.Qlink
  alias Qlarius.Referrals
  alias Qlarius.Repo
  alias Qlarius.Sponster.Recipients

  @moduletag :capture_log

  setup do
    previous = Application.get_env(:qlarius, :auth_sheet)

    Application.put_env(
      :qlarius,
      :auth_sheet,
      Keyword.merge(previous || [], on_qlink_page: true)
    )

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :auth_sheet),
        else: Application.put_env(:qlarius, :auth_sheet, previous)
    end)

    :ok
  end

  test "qlink signup with no creator membership still applies the recipient referral code", %{
    conn: conn
  } do
    {:ok, %{user: owner_user}} =
      Accounts.register_new_user(%{
        alias: "qlink-owner-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        mobile_number: "+1555010#{:rand.uniform(8999) + 1000}"
      })

    {:ok, creator} =
      Creators.create_creator(%{
        "name" => "No Membership Creator #{System.unique_integer([:positive])}"
      })

    # Intentionally no Creators.create_creator_membership/3 — empty users.
    creator = Repo.preload(creator, :users)
    assert creator.users == []

    referral_code = Referrals.generate_referral_code("recipient")

    {:ok, recipient} =
      Recipients.create_recipient(%{
        "user_id" => owner_user.id,
        "name" => "Qlink Recipient",
        "site_url" => "https://example.com/qlink-recipient",
        "recipient_type_id" => 1,
        "split_code" => Ecto.UUID.generate(),
        "referral_code" => referral_code,
        "creator_id" => creator.id,
        "is_primary" => true
      })

    page_alias = "qlinkref#{System.unique_integer([:positive])}"

    {:ok, page} =
      Qlink.create_page(%{
        "alias" => page_alias,
        "slug" => page_alias,
        "title" => "Referral Gap Page",
        "creator_id" => creator.id,
        "recipient_id" => recipient.id,
        "is_published" => true
      })

    assert page.recipient_id == recipient.id

    # `/@alias` is host-scoped to localhost / qlink.qadabra.app in the router.
    conn = %{conn | host: "localhost"}

    {:ok, view, html} = live(conn, "/@#{page_alias}")
    assert html =~ "Referral Gap Page"
    assert html =~ ~s(id="qlink-auth-sheet")

    ctx = :sys.get_state(view.pid).socket.assigns.auth_referral_context
    assert %Referrals.Context{source: :url, code: ^referral_code} = ctx

    {:ok, %{me_file: me_file}} =
      Accounts.register_new_user(
        %{
          alias: "referred-#{System.unique_integer([:positive])}",
          date_of_birth: ~D[1991-02-02],
          mobile_number: "+1555011#{:rand.uniform(8999) + 1000}"
        },
        Referrals.Context.code(ctx),
        source: Referrals.Context.source(ctx)
      )

    referral = Referrals.get_referral_by_me_file(me_file.id)
    assert referral.referrer_type == "recipient"
    assert referral.referrer_id == recipient.id
    assert referral.source == "url"
  end
end
