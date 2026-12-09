defmodule Mix.Tasks.Qlarius.AnonymizeContentEngagementTest do
  use Qlarius.DataCase, async: false

  import ExUnit.CaptureIO

  alias Qlarius.Accounts
  alias Qlarius.Creators
  alias Qlarius.Maintenance.AnonymizeContentEngagementEvents
  alias Qlarius.Repo
  alias Qlarius.Tiqit.Arcade.{Catalog, ContentGroup, ContentPiece}
  alias Qlarius.Tiqit.ContentEngagementEvent
  import Qlarius.TargetingFixtures

  setup do
    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "anon-eng-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01]
      })

    user = Repo.preload(user, :me_file)
    creator = creator_fixture()
    {:ok, _} = Creators.create_creator_membership(creator.id, user.id, :owner)

    catalog =
      %Catalog{creator_id: creator.id}
      |> Catalog.changeset(%{
        name: "Cat #{System.unique_integer([:positive])}",
        url: "https://example.com/#{System.unique_integer([:positive])}",
        type: :catalog,
        group_type: :show,
        piece_type: :episode
      })
      |> Repo.insert!()

    group =
      %ContentGroup{catalog_id: catalog.id}
      |> ContentGroup.changeset(%{title: "Show"})
      |> Repo.insert!()

    piece =
      %ContentPiece{content_group_id: group.id}
      |> ContentPiece.changeset(%{title: "Episode", date_published: ~D[2025-06-01]})
      |> Repo.insert!()

    identified =
      insert_event!(%{
        type: :click,
        surface: :direct,
        content_piece_id: piece.id,
        content_piece_id_ss: piece.id,
        creator_id: creator.id,
        creator_id_ss: creator.id,
        me_file_id: user.me_file.id,
        session_id: "sess-keep-out",
        matching_tags_snapshot: %{"tags" => [%{"trait_name" => "Music"}]}
      })

    clean =
      insert_event!(%{
        type: :content_open,
        surface: :browse,
        content_piece_id: piece.id,
        content_piece_id_ss: piece.id,
        creator_id: creator.id,
        creator_id_ss: creator.id
      })

    %{identified: identified, clean: clean}
  end

  test "dry run reports counts and leaves rows unchanged", ctx do
    dry =
      capture_io(fn ->
        assert {:ok, %{mode: :dry_run, updated: 0, counts: counts}} =
                 AnonymizeContentEngagementEvents.run(dry_run: true)

        assert counts.with_any_identifying >= 1
        assert counts.with_me_file_id >= 1
        assert counts.with_session_id >= 1
        assert counts.with_matching_tags_snapshot >= 1
      end)

    assert dry =~ "Dry run only"
    assert dry =~ "Rows with any identifying field:"

    reloaded = Repo.get!(ContentEngagementEvent, ctx.identified.id)
    assert reloaded.me_file_id == ctx.identified.me_file_id
    assert reloaded.session_id == "sess-keep-out"
    assert reloaded.matching_tags_snapshot["tags"]
  end

  test "real run nulls identifying fields on matching rows only", ctx do
    confirm =
      capture_io(fn ->
        assert {:ok, %{mode: :updated, updated: updated}} =
                 AnonymizeContentEngagementEvents.run(dry_run: false)

        assert updated >= 1
      end)

    assert confirm =~ "Updated rows:"

    cleared = Repo.get!(ContentEngagementEvent, ctx.identified.id)
    assert is_nil(cleared.me_file_id)
    assert is_nil(cleared.session_id)
    assert is_nil(cleared.matching_tags_snapshot)
    assert cleared.surface == :direct

    still_clean = Repo.get!(ContentEngagementEvent, ctx.clean.id)
    assert still_clean.surface == :browse
    assert is_nil(still_clean.me_file_id)
  end

  test "mix task dry run and --confirm delegate to the maintenance module", ctx do
    dry =
      capture_io(fn ->
        Mix.Task.rerun("qlarius.anonymize_content_engagement", [])
      end)

    assert dry =~ "Dry run only"
    assert Repo.get!(ContentEngagementEvent, ctx.identified.id).me_file_id

    confirm =
      capture_io(fn ->
        Mix.Task.rerun("qlarius.anonymize_content_engagement", ["--confirm"])
      end)

    assert confirm =~ "Updated rows:"
    assert is_nil(Repo.get!(ContentEngagementEvent, ctx.identified.id).me_file_id)
  end

  defp insert_event!(attrs) do
    %ContentEngagementEvent{}
    |> ContentEngagementEvent.changeset(attrs)
    |> Repo.insert!()
  end
end
