defmodule QlariusWeb.MeFileTagExportPanelTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures
  import Qlarius.WidgetAuthFixtures

  alias Qlarius.{Accounts, MeCP, Repo}

  test "phone verification unlocks Very personal tags only for the Settings copy", %{conn: conn} do
    previous = Application.get_env(:qlarius, :bypass_phone_verification)
    Application.put_env(:qlarius, :bypass_phone_verification, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:qlarius, :bypass_phone_verification),
        else: Application.put_env(:qlarius, :bypass_phone_verification, previous)
    end)

    user = registered_user_fixture(%{mobile_number: "+15550108314"})
    file = Accounts.get_me_file_by_user_id(user.id)
    grant = insert_grant!(file, insert_client!(), %{user_id: user.id})

    trait =
      insert_category!("Goals")
      |> insert_trait!("Health goal")
      |> Ecto.Changeset.change(sensitivity_score: 2)
      |> Repo.update!()

    insert_tag!(file, trait, "Sleep better")

    {:ok, view, html} =
      conn |> log_in_user(user) |> live(~p"/settings?setting=me_file_tag_export")

    refute html =~ "Sleep better"
    view |> element("[phx-click=send_export_code]") |> render_click()
    panel = with_target(view, "#me-file-tag-export-panel")
    refute render_hook(panel, "verify_export_code", %{"code" => "111111"}) =~ "Sleep better"
    render_hook(panel, "verify_export_code", %{"code" => "000000"})
    assert has_element?(view, "#mefile-tag-export", "Sleep better")

    assert {:ok, export} = MeCP.request_export(grant)
    refute Jason.encode!(export) =~ "Sleep better"
  end

  test "the locked panel masks the phone and does not show the export" do
    html =
      render_component(QlariusWeb.MeFileTagExportPanel,
        id: "me-file-tag-export-panel",
        current_scope: %{
          true_user: %{mobile_number_encrypted: "+15551234567"},
          user: %{me_file: %{id: 1}}
        }
      )

    assert html =~ "MeFile Tag Export"
    assert html =~ "Text me a code"
    assert html =~ "6-digit code"
    assert html =~ "This copy includes Very personal tags. Keep it somewhere safe."
    assert html =~ "···4567"
    refute html =~ "acting as a proxy"
    refute html =~ "5551234567"
    refute html =~ "mefile-tag-export\""
    refute html =~ ~s(id="mefile-tag-export")
  end

  test "an account with no mobile number cannot send a code" do
    html =
      render_component(QlariusWeb.MeFileTagExportPanel,
        id: "me-file-tag-export-panel",
        current_scope: %{
          true_user: %{mobile_number_encrypted: nil},
          user: %{me_file: %{id: 1}}
        }
      )

    assert html =~ "Add a mobile number"
    refute html =~ "Text me a code"
  end

  test "the proxy note shows only while an admin is using a proxy" do
    admin_proxy =
      render_component(QlariusWeb.MeFileTagExportPanel,
        id: "me-file-tag-export-panel",
        current_scope: %{
          true_user: %{id: 1, role: "admin", mobile_number_encrypted: "+15551234567"},
          user: %{id: 2, me_file: %{id: 9}}
        }
      )

    own_mefile =
      render_component(QlariusWeb.MeFileTagExportPanel,
        id: "me-file-tag-export-panel",
        current_scope: %{
          true_user: %{id: 1, role: "admin", mobile_number_encrypted: "+15551234567"},
          user: %{id: 1, me_file: %{id: 9}}
        }
      )

    assert admin_proxy =~ "While you are acting as a proxy"
    refute own_mefile =~ "While you are acting as a proxy"
  end
end
