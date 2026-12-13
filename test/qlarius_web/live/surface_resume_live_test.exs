defmodule QlariusWeb.SurfaceResumeLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Qlarius.Accounts
  alias Qlarius.Accounts.SignupIntent
  alias Qlarius.Repo
  alias Qlarius.Sponster.Recipient
  alias Qlarius.Wallets.LedgerEvent

  test "a saved tip reopens the confirmation and does not create a request", %{conn: conn} do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "tip-resume-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    recipient =
      %Recipient{}
      |> Recipient.changeset(%{
        user_id: user.id,
        name: "Resume Recipient",
        site_url: "https://example.com",
        recipient_type_id: 1,
        split_code: Ecto.UUID.generate()
      })
      |> Repo.insert!()

    conn =
      conn
      |> log_in_user(user)
      |> put_session(:qadabra_resume, "tip:#{recipient.id}:1.00")

    {:ok, _view, html} = live(conn, "/widgets/insta_tip?split_code=#{recipient.split_code}")

    assert html =~ "Confirm tip"
    assert html =~ "Open available ads"
    refute html =~ "InstaTip sent"

    refute Repo.exists?(from e in LedgerEvent, where: e.requested_by_user_id == ^user.id)
  end

  test "a saved ad drawer with no ads stays on the publisher page", %{conn: conn} do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "drawer-resume-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    {:ok, %{user: creator}} =
      Accounts.register_new_user(%{
        alias: "drawer-creator-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    recipient =
      %Recipient{}
      |> Recipient.changeset(%{
        user_id: creator.id,
        name: "Drawer Recipient",
        site_url: "https://example.com",
        recipient_type_id: 1,
        split_code: Ecto.UUID.generate()
      })
      |> Repo.insert!()

    conn =
      conn
      |> log_in_user(user)
      |> put_session(:qadabra_resume, "drawer:#{recipient.id}")

    {:ok, view, _html} = live(conn, "/widgets/ads_ext/#{recipient.split_code}")
    html = wait_for(view, "No ads are ready")

    assert html =~ "No ads are ready"
    refute html =~ "Confirm tip"
  end

  test "utm_brand is stored from the inbound query", %{conn: conn} do
    conn = get(conn, "/connect?utm_brand=qlink&return_to=/tiqit/share/local-token")
    intent = get_session(conn, SignupIntent.session_key())

    assert intent["brand"] == "qlink"
    assert intent["return_to"] == "/tiqit/share/local-token"

    assert SignupIntent.destination(intent, account: :new, ads_available: true) ==
             "/tiqit/share/local-token"
  end

  defp wait_for(view, text, tries \\ 20) do
    html = render(view)

    if html =~ text or tries == 0 do
      html
    else
      Process.sleep(25)
      wait_for(view, text, tries - 1)
    end
  end
end
