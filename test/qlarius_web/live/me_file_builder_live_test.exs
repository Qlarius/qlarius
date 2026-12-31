defmodule QlariusWeb.MeFileBuilderLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts
  alias Qlarius.Accounts.Acknowledgements
  alias Qlarius.Accounts.UserAcknowledgement
  alias Qlarius.MeCP.Suggestions
  alias Qlarius.MeCP.Suggestions.TagSuggestion
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.Surveys.Survey
  alias Qlarius.YouData.Surveys.SurveyCategory
  alias Qlarius.YouData.Surveys.SurveyQuestion
  alias Qlarius.YouData.Surveys.SurveyQuestionSurvey
  alias Qlarius.YouData.Traits.Trait
  alias Qlarius.YouData.Traits.TraitRelationship

  setup %{conn: conn} do
    trait = fn attrs ->
      Repo.insert!(
        struct(
          Trait,
          Map.merge(%{input_type: "text", display_order: 1, modified_by: 0, added_by: 0}, attrs)
        )
      )
    end

    sex = trait.(%{id: 1, trait_name: "Sex"})
    age = trait.(%{id: 93, trait_name: "Age"})
    male = trait.(%{id: 3, parent_trait_id: sex.id, trait_name: "Male"})
    age_25_34 = trait.(%{id: 200_093, parent_trait_id: age.id, trait_name: "25-34"})

    case Repo.query!("SELECT pg_get_serial_sequence('traits', 'id')") do
      %{rows: [[seq]]} when is_binary(seq) ->
        Repo.query!(
          "SELECT setval(to_regclass($1), (SELECT COALESCE(MAX(id), 1) FROM traits))",
          [seq]
        )

      _ ->
        :ok
    end

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "builder-lv-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        sex_trait_id: male.id,
        age_trait_id: age_25_34.id
      })

    %{conn: log_in_user(conn, user), user: user}
  end

  # Arts and Crafts (multi-select, in an active survey) with Painting on file
  # and a Qai suggestion that mentions Painting and Pottery.
  defp seed_suggestion(%{user: user}) do
    me_file = Repo.preload(user, :me_file).me_file
    hobbies = insert_category!("Hobbies")

    crafts =
      hobbies
      |> insert_trait!("Arts and Crafts")
      |> Ecto.Changeset.change(input_type: "multi_select")
      |> Repo.update!()
      |> survey_trait!("Select the arts and crafts activities below that interest you.")

    painting = insert_trait!(nil, "Painting", parent_trait_id: crafts.id, display_order: 1)
    pottery = insert_trait!(nil, "Pottery", parent_trait_id: crafts.id, display_order: 2)
    insert_tag!(me_file, painting, "Painting")

    grant = insert_grant!(me_file, insert_client!(%{name: "Qai"}), %{tier: 2, scope: %{}})

    {:ok, suggestion} =
      Suggestions.create_suggestion(grant, crafts.id, %{
        proposed_values: ["Painting", "Pottery"],
        reason: "User mentioned they are considering taking up pottery."
      })

    %{
      me_file: me_file,
      crafts: crafts,
      painting: painting,
      pottery: pottery,
      suggestion: suggestion
    }
  end

  describe "sensitivity across MeFile and Builder" do
    setup :seed_suggestion

    test "Everyday tags show no sensitivity in cards or the editor", ctx do
      {:ok, view, _} = live(ctx.conn, ~p"/me_file_builder?q=pottery")
      render_async(view)

      card = "#trait-card-#{ctx.crafts.id}"
      view |> element("button[aria-label='Show as List']") |> render_click()
      assert has_element?(view, "#{card}.mefile-row")
      refute has_element?(view, "[data-sensitivity-score]")
      view |> element("button[aria-label='Show as Tags']") |> render_click()
      assert has_element?(view, "#{card}.trait-tag")
      refute has_element?(view, "[data-sensitivity-score]")
      view |> element(card) |> render_click()
      assert has_element?(view, ".tag-edit-modal.modal-open")
      refute has_element?(view, "[data-sensitivity-score]")
      refute has_element?(view, "#tag-sensitivity-guide-#{ctx.crafts.id}")
      refute has_element?(view, "#sensitivity-notice")
      render_click(view, "start_tagging")
      refute Acknowledgements.notice_seen?(ctx.me_file.id)
      render_click(view, "close_modal")
      refute has_element?(view, "[data-sensitivity-score]")
    end

    test "the first sensitive edit shows the notice, then the editor, and later ones open directly",
         ctx do
      set_score(ctx.crafts, 1)
      {:ok, view, _} = live(ctx.conn, ~p"/me_file_builder?view=index")
      render_async(view)

      card = "#qai-suggestion-#{ctx.suggestion.id}"
      refute has_element?(view, "#{card} [data-sensitivity-score]")
      refute has_element?(view, "#sensitivity-notice")
      view |> element("#{card} [phx-click=open_suggestion]") |> render_click()
      assert has_element?(view, "#sensitivity-notice")
      refute has_element?(view, ".tag-edit-modal.modal-open")
      view |> element("#sensitivity-notice-later", "Not now") |> render_click()
      refute has_element?(view, "#sensitivity-notice")
      refute Acknowledgements.accepted?(ctx.me_file.id)

      view |> element("#{card} [phx-click=open_suggestion]") |> render_click()
      view |> element("#sensitivity-notice-start", "I understand") |> render_click()
      assert Acknowledgements.accepted?(ctx.me_file.id)
      refute has_element?(view, "#sensitivity-notice")

      assert has_element?(
               view,
               ".tag-edit-modal.modal-open [data-sensitivity-score='1']",
               "Personal"
             )

      refute has_element?(view, "[data-sensitivity-score='1']", "Sensitivity:")
      assert has_element?(view, "[data-sensitivity-score='1'] .bg-yellow-400")
      guide = "#tag-sensitivity-guide-#{ctx.crafts.id}"
      assert has_element?(view, "#{guide}[phx-hook=Popover][data-trigger=click]")
      assert has_element?(view, "#{guide} button[aria-label='About tag sensitivity']", "?")
      notice = Acknowledgements.notice()

      for text <- [notice.title, notice.footer | notice.body] do
        assert has_element?(view, "#{guide}-content", text)
      end

      assert has_element?(
               view,
               "#{guide}-content img[alt='YouData'][src='/images/YouData_logo_color_horiz.svg']"
             )

      assert has_element?(view, "#{guide}-content", "Dots show how personal a tag may feel.")
      assert has_element?(view, "#{guide}-content", "#meismine")
      refute has_element?(view, "#{guide} [phx-click=start_tagging]")

      assert has_element?(view, "#trait-#{ctx.pottery.id}[checked]")
      assert has_element?(view, "#trait-#{ctx.painting.id}[checked]")
      assert has_element?(view, ".tag-edit-chat-note", "Pottery")
      assert Repo.get!(TagSuggestion, ctx.suggestion.id).status == "pending"
      assert tagged_ids(ctx) == [ctx.painting.id]

      set_score(ctx.crafts, 2)
      {:ok, file, _} = live(ctx.conn, ~p"/me_file")
      render_async(file)
      file |> element("#trait-card-#{ctx.crafts.id}") |> render_click()
      assert has_element?(file, ".tag-edit-modal.modal-open [data-sensitivity-score='2']")
      assert has_element?(file, "[data-sensitivity-score='2'] .bg-orange-300")
      assert has_element?(file, ".tag-edit-modal.modal-open", "You can remove it anytime.")
      refute has_element?(file, "#sensitivity-notice")
    end

    test "a survey deep link only prompts on editing; inline Skip never acknowledges", ctx do
      parent =
        insert_category!("Preferences")
        |> question!("Private topic", %{input_type: "single_select", sensitivity_score: 2})
        |> survey_trait!()

      skip = insert_skip(parent)
      question = Repo.get_by!(SurveyQuestion, trait_id: parent.id)
      link = Repo.get_by!(SurveyQuestionSurvey, survey_question_id: question.id)

      {:ok, view, _} = live(ctx.conn, ~p"/me_file_builder?survey_id=#{link.survey_id}")
      card = "#trait-card-#{parent.id}"
      refute has_element?(view, "#{card} [data-sensitivity-score]")
      refute has_element?(view, "#sensitivity-notice")
      view |> element("#{card} [phx-click=skip_parent_trait]") |> render_click()
      refute has_element?(view, "#sensitivity-notice")
      refute Acknowledgements.notice_seen?(ctx.me_file.id)
      assert [%{trait_id: id}] = MeFiles.existing_tags_per_parent_trait(ctx.me_file.id, parent.id)
      assert id == skip.id

      view |> element(card) |> render_click()
      assert has_element?(view, "#sensitivity-notice")
      view |> element("[phx-click=start_tagging]") |> render_click()
      assert has_element?(view, "#trait-#{skip.id}[checked]")
      assert has_element?(view, ".survey-progress")
      refute has_element?(view, "#sensitivity-notice")
    end

    test "the branded notice is trait-neutral and cannot replace an answer", ctx do
      set_score(ctx.crafts, 2)
      skip = insert_skip(ctx.crafts)
      {:ok, view, _} = live(ctx.conn, ~p"/me_file")
      render_async(view)

      card = "#trait-card-#{ctx.crafts.id}"
      refute has_element?(view, "#{card} [data-sensitivity-score]")
      refute has_element?(view, "#sensitivity-notice")
      view |> element(card) |> render_click()
      panel = "#sensitivity-notice-panel"
      assert has_element?(view, "#{panel} h2", "A quick note about data sensitivity")
      refute has_element?(view, panel, ctx.crafts.trait_name)
      refute has_element?(view, panel, "Prefer not to say")
      refute has_element?(view, "#{panel} [phx-click=skip_trait]")

      assert has_element?(
               view,
               "#{panel} img[alt='YouData'][src='/images/YouData_logo_color_horiz.svg']"
             )

      assert has_element?(view, panel, "#meismine")
      assert has_element?(view, "#sensitivity-notice-start", "I understand")
      assert has_element?(view, "#sensitivity-notice-later", "Not now")
      view |> element("#{panel} [aria-label='Close notice']") |> render_click()
      refute has_element?(view, "#sensitivity-notice")
      refute Acknowledgements.notice_seen?(ctx.me_file.id)
      assert tagged_ids(ctx) == [ctx.painting.id]

      view |> element(card) |> render_click()
      view |> element("#sensitivity-notice-start") |> render_click()
      assert has_element?(view, "#trait-#{skip.id}")
      assert tagged_ids(ctx) == [ctx.painting.id]
    end

    test "review stays passive until Edit tag, and Cancel does not acknowledge", ctx do
      ctx.crafts
      |> Ecto.Changeset.change(sensitivity_score: 2, ideal_min_tags: 2)
      |> Repo.update!()

      {:ok, view, _} = live(ctx.conn, ~p"/me_file")
      render_async(view)
      view |> element("#trait-card-#{ctx.crafts.id}") |> render_click()
      assert has_element?(view, ".tag-edit-modal.modal-open [data-sensitivity-score='2']")
      refute has_element?(view, "#sensitivity-notice")
      view |> element("[phx-click=begin_tag_edit]") |> render_click()
      assert has_element?(view, "#sensitivity-notice")
      render_click(view, "close_modal")
      refute has_element?(view, "#sensitivity-notice")
      refute Acknowledgements.notice_seen?(ctx.me_file.id)
    end

    test "trait deep links acknowledge only the active persona, attributed to the signed-in user",
         ctx do
      set_score(ctx.crafts, 2)

      {:ok, %{user: proxy, me_file: proxy_file}} =
        Accounts.register_new_user(%{
          alias: "proxy-#{System.unique_integer([:positive])}",
          date_of_birth: ~D[1990-01-01],
          sex_trait_id: 3,
          age_trait_id: 200_093,
          true_user_id: ctx.user.id
        })

      {:ok, _} = Accounts.activate_proxy_user(ctx.user.id, proxy.id)

      {:ok, view, _} = live(ctx.conn, ~p"/me_file_builder?trait_id=#{ctx.crafts.id}")
      assert has_element?(view, "#sensitivity-notice")
      view |> element("[phx-click=start_tagging]") |> render_click()
      render_click(view, "start_tagging")
      assert has_element?(view, ".tag-edit-modal.modal-open", "Arts and Crafts")
      refute Acknowledgements.notice_seen?(ctx.me_file.id)

      row =
        Repo.get_by!(UserAcknowledgement,
          me_file_id: proxy_file.id,
          kind: "sensitivity_notice_seen"
        )

      assert row.user_id == ctx.user.id
      assert row.screen == "me_file_builder"
    end

    for surface <- [:me_file, :me_file_builder] do
      @surface surface
      test "#{surface} preserves the submitted selection if the score changes while editing",
           ctx do
        view = open_editor(@surface, ctx)
        refute has_element?(view, "#sensitivity-notice")

        set_score(ctx.crafts, 2)
        submit_answer(view, ctx.crafts, ctx.pottery)
        assert has_element?(view, "#sensitivity-notice")
        refute has_element?(view, ".tag-edit-modal.modal-open")
        assert has_element?(view, ".tag-edit-modal [data-sensitivity-score='2']")
        assert tagged_ids(ctx) == [ctx.painting.id]
        assert Repo.get!(TagSuggestion, ctx.suggestion.id).status == "pending"

        view |> element("[phx-click=start_tagging]") |> render_click()
        refute has_element?(view, "#sensitivity-notice")
        assert has_element?(view, "#trait-#{ctx.pottery.id}[checked]")
        refute has_element?(view, "#trait-#{ctx.painting.id}[checked]")
        assert tagged_ids(ctx) == [ctx.painting.id]
        submit_answer(view, ctx.crafts, ctx.pottery)
        assert tagged_ids(ctx) == [ctx.pottery.id]
        refute has_element?(view, ".tag-edit-modal.modal-open")
      end
    end
  end

  defp open_editor(:me_file, ctx) do
    {:ok, view, _} = live(ctx.conn, ~p"/me_file")
    render_async(view)
    view |> element("#trait-card-#{ctx.crafts.id}") |> render_click()
    view
  end

  defp open_editor(:me_file_builder, ctx) do
    {:ok, view, _} = live(ctx.conn, ~p"/me_file_builder?suggestion=#{ctx.suggestion.id}")
    render_async(view)
    view
  end

  defp set_score(trait, score) do
    trait |> Ecto.Changeset.change(sensitivity_score: score) |> Repo.update!()
  end

  defp insert_skip(parent) do
    insert_trait!(nil, "Prefer not to say", parent_trait_id: parent.id)
    |> Ecto.Changeset.change(is_skipped_tag: true, is_exclusive: true)
    |> Repo.update!()
  end

  defp tagged_ids(ctx) do
    MeFiles.existing_tags_per_parent_trait(ctx.me_file.id, ctx.crafts.id)
    |> Enum.map(& &1.trait_id)
  end

  defp submit_answer(view, parent, child) do
    render_submit(view, "save_tags", %{
      "trait_id" => to_string(parent.id),
      "child_trait_ids" => [to_string(child.id)]
    })
  end

  describe "Qai suggestions" do
    setup :seed_suggestion

    test "the card names the trait and the new value; a tap opens its editor pre-ticked", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?view=index")
      html = render_async(view)

      card = "#qai-suggestion-#{ctx.suggestion.id}"
      assert has_element?(view, card, "Arts and Crafts")
      assert has_element?(view, "#{card} .qai-suggestion__add", "Add Pottery")
      refute has_element?(view, "#{card} .qai-suggestion__add", "Painting")
      assert html =~ "Suggested by Qai"

      view |> element("#{card} button[phx-click=open_suggestion]") |> render_click()

      assert has_element?(view, ".tag-edit-modal.modal-open")
      assert has_element?(view, "#trait-#{ctx.pottery.id}[checked]")
      assert has_element?(view, "#trait-#{ctx.painting.id}[checked]")
      assert has_element?(view, ".tag-option--from-chat", "Pottery")
      assert has_element?(view, ".tag-edit-chat-note", "Ticked from your chat: Pottery")
    end

    test "saving the editor adds the value and resolves the suggestion", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?suggestion=#{ctx.suggestion.id}")
      render_async(view)
      assert has_element?(view, "#trait-#{ctx.pottery.id}[checked]")

      render_hook(view, "save_tags", %{
        "me_file_id" => to_string(ctx.me_file.id),
        "trait_id" => to_string(ctx.crafts.id),
        "child_trait_ids" => [to_string(ctx.painting.id), to_string(ctx.pottery.id)]
      })

      tagged =
        ctx.me_file.id
        |> Qlarius.YouData.MeFiles.existing_tags_per_parent_trait(ctx.crafts.id)
        |> Enum.map(& &1.trait_id)
        |> Enum.sort()

      assert tagged == Enum.sort([ctx.painting.id, ctx.pottery.id])
      assert Repo.get!(TagSuggestion, ctx.suggestion.id).status == "accepted"
      refute has_element?(view, "#qai-suggestion-#{ctx.suggestion.id}")
    end

    test "saving with nothing selected keeps the tags and asks for an answer", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?suggestion=#{ctx.suggestion.id}")
      render_async(view)
      assert has_element?(view, "#trait-#{ctx.painting.id}[checked]")

      render_change(view, "sync_tag_selection", %{
        "me_file_id" => to_string(ctx.me_file.id),
        "trait_id" => to_string(ctx.crafts.id)
      })

      assert has_element?(view, "button[type=submit][disabled]", "Save")
      refute render(view) =~ "Select at least one answer."

      render_submit(view, "save_tags", %{
        "me_file_id" => to_string(ctx.me_file.id),
        "trait_id" => to_string(ctx.crafts.id)
      })

      tagged =
        ctx.me_file.id
        |> Qlarius.YouData.MeFiles.existing_tags_per_parent_trait(ctx.crafts.id)
        |> Enum.map(& &1.trait_id)

      assert tagged == [ctx.painting.id]
      assert has_element?(view, ".tag-edit-modal.modal-open")
      assert render(view) =~ "Select at least one answer."
    end

    test "a link to someone else's or a resolved suggestion opens nothing", ctx do
      other = Repo.insert!(%Qlarius.YouData.MeFiles.MeFile{})
      grant = insert_grant!(other, insert_client!(), %{tier: 2, scope: %{}})
      {:ok, theirs} = Suggestions.create_suggestion(grant, ctx.crafts.id, %{})

      {:ok, view, html} = live(ctx.conn, ~p"/me_file_builder?suggestion=#{theirs.id}")
      assert html =~ "That suggestion has already been answered or dismissed."
      refute has_element?(view, ".tag-edit-modal.modal-open")
    end

    test "Dismiss removes the card", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?view=index")
      render_async(view)

      view
      |> element("#qai-suggestion-#{ctx.suggestion.id} button[phx-click=dismiss_suggestion]")
      |> render_click()

      refute has_element?(view, "#qai-suggestion-#{ctx.suggestion.id}")
      assert Repo.get!(TagSuggestion, ctx.suggestion.id).status == "dismissed"
    end
  end

  describe "search" do
    setup :seed_suggestion

    setup %{me_file: me_file} do
      # These assertions exercise list rows; new MeFiles default to the tag grid.
      {:ok, _} = MeFiles.update_tag_display_mode(me_file, "list")
      :ok
    end

    test "?q= prefills the search; results name the trait and the tags on file", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?q=pottery")

      assert has_element?(view, "#builder-trait-search-input[value=pottery]")
      render_async(view)

      assert has_element?(
               view,
               "#trait-card-#{ctx.crafts.id} .mefile-row__label",
               "Arts and Crafts"
             )

      assert has_element?(view, "#trait-card-#{ctx.crafts.id} .mefile-row__value", "Painting")
      assert has_element?(view, "#trait-card-#{ctx.crafts.id}", "Match: Pottery")

      view |> element("#trait-card-#{ctx.crafts.id}") |> render_click()

      assert has_element?(view, ".tag-edit-modal.modal-open")
      assert has_element?(view, "#trait-#{ctx.painting.id}[checked]")
      refute has_element?(view, "#trait-#{ctx.pottery.id}[checked]")
    end

    test "search terms find a trait; clearing the search shows the index again", ctx do
      ctx.pottery |> Ecto.Changeset.change(search_terms: ["ceramics"]) |> Repo.update!()
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?view=index")
      render_async(view)

      view |> element("button[aria-label='Search tags']") |> render_click()
      html = view |> form("#builder-trait-search", %{q: "ceramics"}) |> render_change()
      assert html =~ "builder-trait-results-skeleton" or html =~ "Arts and Crafts"

      if html =~ "builder-trait-results-skeleton" do
        assert html =~ "Filtered on"
        assert html =~ "ceramics"
      end

      render_async(view)

      assert has_element?(
               view,
               "#trait-card-#{ctx.crafts.id} .mefile-row__label",
               "Arts and Crafts"
             )

      assert has_element?(view, "#trait-card-#{ctx.crafts.id}", "Match: Pottery")
      refute has_element?(view, "#builder-trait-results-skeleton")

      html = view |> form("#builder-trait-search", %{q: "zzzunknown"}) |> render_change()
      assert html =~ "builder-results--pending"
      refute has_element?(view, "#builder-trait-results-skeleton")

      render_async(view)
      assert has_element?(view, "#builder-trait-results", ~s(No tags match "zzzunknown"))

      view |> element("button[phx-click=clear_trait_search]") |> render_click()
      refute has_element?(view, "#builder-trait-results")
      assert has_element?(view, "#qai-suggestion-#{ctx.suggestion.id}")

      view |> form("#builder-trait-search", %{q: "ca"}) |> render_change()
      refute has_element?(view, "#builder-trait-results")
      refute has_element?(view, "#builder-trait-results-skeleton")
      assert has_element?(view, "#qai-suggestion-#{ctx.suggestion.id}")
    end

    test "a hit on the topic name does not cite a tag value or the category", ctx do
      token = "zedqua#{System.unique_integer([:positive])}"
      category = insert_category!("Notes")

      parent =
        category
        |> insert_trait!("Topic #{token}")
        |> survey_trait!()

      insert_trait!(nil, "Value #{token}", parent_trait_id: parent.id)

      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?q=#{token}")
      render_async(view)

      assert has_element?(view, "#trait-card-#{parent.id} .mefile-row__label", parent.trait_name)
      refute has_element?(view, "#trait-card-#{parent.id}", "Matches")
      refute has_element?(view, "#trait-card-#{parent.id}", category.name)
    end

    test "the Related link searches for the value from chat", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?view=index")
      render_async(view)

      view |> element("#qai-suggestion-#{ctx.suggestion.id} a", "Related") |> render_click()
      assert_patch(view, ~p"/me_file_builder?view=index&q=Pottery")
      render_async(view)
      assert has_element?(view, "#builder-trait-results", "Arts and Crafts")
    end

    test "{:me_file_stats_updated, id} does not clobber Builder trait nudges", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?q=pottery")
      render_async(view)

      view |> element("button[aria-label='Show as Tags']") |> render_click()

      assert has_element?(
               view,
               "#trait-card-#{ctx.crafts.id} .trait-tag__name",
               "Arts and Crafts"
             )

      me_file_id = Repo.preload(ctx.user, :me_file).me_file.id
      ref = Process.monitor(view.pid)

      send(view.pid, {:me_file_stats_updated, me_file_id})
      _html = render(view)

      refute_receive {:DOWN, ^ref, :process, _pid, _reason}
    end

    test "saving from a result shows the new tag values on that row", ctx do
      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?q=pottery")
      render_async(view)

      render_hook(view, "save_tags", %{
        "me_file_id" => to_string(ctx.me_file.id),
        "trait_id" => to_string(ctx.crafts.id),
        "child_trait_ids" => [to_string(ctx.painting.id), to_string(ctx.pottery.id)]
      })

      assert has_element?(
               view,
               "#trait-card-#{ctx.crafts.id} .mefile-row__value",
               "Painting · Pottery"
             )

      view |> element("button[aria-label='Show as Tags']") |> render_click()

      assert has_element?(
               view,
               "#trait-card-#{ctx.crafts.id} .trait-tag__name",
               "Arts and Crafts"
             )

      assert has_element?(
               view,
               "#trait-card-#{ctx.crafts.id} .trait-tag__values",
               "Painting · Pottery"
             )

      refute has_element?(view, "#trait-card-#{ctx.crafts.id}", "Match:")
    end

    test "a slug hit adds no match line when the query is already on the card", ctx do
      token = "auvo#{System.unique_integer([:positive])}"
      category = insert_category!("Notes")

      named =
        category
        |> insert_trait!("Current #{token} Make")
        |> Ecto.Changeset.change(search_terms: [token])
        |> Repo.update!()
        |> survey_trait!()

      financed =
        category
        |> insert_trait!("Financing")
        |> survey_trait!()

      loan =
        insert_trait!(nil, "#{token} Loan", parent_trait_id: financed.id)
        |> Ecto.Changeset.change(search_terms: [token])
        |> Repo.update!()

      insert_tag!(ctx.me_file, loan, loan.trait_name)

      quiet =
        category
        |> insert_trait!("Desk")
        |> survey_trait!()

      insert_trait!(nil, "Pencil", parent_trait_id: quiet.id)
      |> then(&insert_tag!(ctx.me_file, &1, &1.trait_name))

      repair =
        insert_trait!(nil, "Repair #{token}", parent_trait_id: quiet.id)
        |> Ecto.Changeset.change(search_terms: [token])
        |> Repo.update!()

      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?q=#{token}")
      render_async(view)

      assert has_element?(view, "#trait-card-#{named.id}", named.trait_name)
      refute has_element?(view, "#trait-card-#{named.id}", "Match:")

      assert has_element?(view, "#trait-card-#{financed.id}", loan.trait_name)
      refute has_element?(view, "#trait-card-#{financed.id}", "Match:")

      assert has_element?(view, "#trait-card-#{quiet.id}", "Match: #{repair.trait_name}")
    end

    test "a meta tag is cited when the tag name does not contain the query", ctx do
      token = "zelvo#{System.unique_integer([:positive])}"
      category = insert_category!("Notes")

      parent =
        category
        |> insert_trait!("Campus")
        |> survey_trait!()

      insert_trait!(nil, "35905", parent_trait_id: parent.id)
      |> Ecto.Changeset.change(meta_1: "#{token} City")
      |> Repo.update!()

      {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?q=#{token}")
      render_async(view)

      assert has_element?(view, "#trait-card-#{parent.id}", "Match: #{token} City")
      refute has_element?(view, "#trait-card-#{parent.id}", "35905")
    end
  end

  test "the first paint is the index skeleton; the index replaces it once loaded", %{
    conn: conn
  } do
    dead = conn |> get(~p"/me_file_builder?view=index") |> html_response(200)
    assert dead =~ ~s(id="builder-index-skeleton")
    assert dead =~ ~s(aria-busy="true")
    assert dead =~ "Tap any row to add or edit tags."

    {:ok, view, _html} = live(conn, ~p"/me_file_builder?view=index")
    html = render_async(view)

    refute html =~ "builder-index-skeleton"
    assert html =~ ~s(class="builder-index pt-2")
  end

  test "a topic keeps its progress line until finished, then a check or the worst tag status",
       %{conn: conn, user: user} do
    me_file = Repo.preload(user, :me_file).me_file
    traits = insert_category!("Topics")

    group =
      Repo.insert!(%SurveyCategory{
        survey_category_name: "Quality #{System.unique_integer([:positive])}",
        display_order: 1,
        added_by: 0,
        modified_by: 0
      })

    good = question!(traits, "Good Topic")
    tag_child!(me_file, good, "Yes")
    survey!(group, "Good Topic", [good])

    crowded = question!(traits, "Crowded Topic", %{input_type: "multi_select", ideal_max_tags: 1})
    tag_child!(me_file, crowded, "One")
    tag_child!(me_file, crowded, "Two")
    survey!(group, "Crowded Topic", [crowded])

    over = question!(traits, "Too Many", %{input_type: "multi_select", hard_max_tags: 1})
    tag_child!(me_file, over, "Only")
    tag_child!(me_file, over, "Extra")
    # One over the limit is only a yellow warning; two over is red.
    tag_child!(me_file, over, "Another")
    survey!(group, "Open Topic", [over, question!(traits, "Still open")])

    {:ok, view, _html} = live(conn, ~p"/me_file_builder?view=index")
    render_async(view)

    good_row = render(element(view, "button.builder-row", "Good Topic"))
    assert good_row =~ "builder-row__done"
    refute good_row =~ "survey-alert"
    refute good_row =~ "progress-line"

    crowded_row = render(element(view, "button.builder-row", "Crowded Topic"))
    assert crowded_row =~ "survey-alert--yellow"
    assert crowded_row =~ "Needs review"
    refute crowded_row =~ "builder-row__done"
    refute crowded_row =~ "progress-line"

    open_row = render(element(view, "button.builder-row", "Open Topic"))
    assert open_row =~ "progress-line"
    assert open_row =~ "1/2"
    assert open_row =~ "survey-alert--red"
    assert open_row =~ "Needs attention"
    refute open_row =~ "builder-row__done"

    view |> element("button.builder-row", "Crowded Topic") |> render_click()
    assert has_element?(view, ".survey-progress", "Needs review")
    refute has_element?(view, ".survey-progress", "All answered")
  end

  test "Index and open survey refresh on save, replacement, and removal without hiding a saved follow-up",
       %{conn: conn, user: user} do
    me_file = Repo.preload(user, :me_file).me_file
    traits = insert_category!("Sports")

    category =
      Repo.insert!(%SurveyCategory{
        survey_category_name: "Sports",
        display_order: 1,
        added_by: 0,
        modified_by: 0
      })

    activities = question!(traits, "Activities", %{input_type: "single_select"})
    cycling = insert_trait!(nil, "Cycling", parent_trait_id: activities.id)
    golf = insert_trait!(nil, "Golf", parent_trait_id: activities.id)
    skip = insert_skip(activities)
    handicap = question!(traits, "Golf handicap", %{input_type: "single_select"})
    value = insert_trait!(nil, "Single figures", parent_trait_id: handicap.id)
    other_value = insert_trait!(nil, "Double digits", parent_trait_id: handicap.id)
    insert_tag!(me_file, cycling, "Cycling")

    Repo.insert!(%TraitRelationship{
      kind: "prerequisite",
      trait_id: handicap.id,
      related_trait_id: golf.id
    })

    sports = survey!(category, "Sports interests", [activities, handicap])
    golf_survey = survey!(category, "Golf only", [handicap])
    sports_row = "button.builder-row[phx-value-id='#{sports.id}']"
    golf_row = "button.builder-row[phx-value-id='#{golf_survey.id}']"
    activities_card = "#trait-card-#{activities.id}"
    handicap_card = "#trait-card-#{handicap.id}"

    {:ok, view, _} = live(conn, ~p"/me_file_builder?view=index")
    render_async(view)
    assert has_element?(view, "#{sports_row} .builder-row__done")
    refute has_element?(view, golf_row)

    view |> element(sports_row) |> render_click()
    assert has_element?(view, ".survey-progress", "All answered")
    refute has_element?(view, handicap_card)

    view |> element(activities_card) |> render_click()
    submit_answer(view, activities, golf)
    assert has_element?(view, ".survey-progress", "1 of 2 answered")
    assert has_element?(view, "#{sports_row} .builder-row__count", "1/2")
    assert has_element?(view, "#{golf_row} .builder-row__count", "0/1")
    assert has_element?(view, ".mefile-category__head", "1/3")

    view |> element(handicap_card) |> render_click()
    submit_answer(view, handicap, value)
    assert has_element?(view, ".survey-progress", "All answered")
    assert has_element?(view, "#{sports_row} .builder-row__done")

    view |> element(activities_card) |> render_click()
    submit_answer(view, activities, skip)
    assert has_element?(view, ".survey-progress", "All answered")
    assert has_element?(view, "#{sports_row} .builder-row__done")
    refute has_element?(view, golf_row)

    view |> element(handicap_card) |> render_click()
    view |> element("button[phx-click='begin_tag_edit']") |> render_click()
    assert has_element?(view, "#trait-#{value.id}[checked]")
    submit_answer(view, handicap, other_value)
    refute has_element?(view, ".tag-edit-modal.modal-open")
    assert has_element?(view, handicap_card, "Double digits")

    view |> element(activities_card) |> render_click()
    submit_answer(view, activities, golf)
    assert has_element?(view, "#{golf_row} .builder-row__done")

    view |> element(activities_card) |> render_click()
    render_click(view, "request_delete_confirm")
    render_click(view, "confirm_delete_tags")
    assert has_element?(view, ".survey-progress", "0 of 1 answered")
    assert has_element?(view, "#{sports_row} .builder-row__count", "0/1")
    refute has_element?(view, golf_row)
    assert has_element?(view, handicap_card, "Double digits")

    {:ok, search, _} = live(conn, ~p"/me_file_builder?q=handicap")
    render_async(search)
    assert has_element?(search, handicap_card, "Double digits")
    search |> element(handicap_card) |> render_click()
    search |> element("button[phx-click='begin_tag_edit']") |> render_click()
    assert has_element?(search, "#trait-#{other_value.id}[checked]")
  end

  defp question!(category, name, attrs \\ %{}) do
    category
    |> insert_trait!(name)
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
  end

  defp survey!(category, name, traits) do
    survey =
      Repo.insert!(%Survey{
        name: name,
        active: true,
        survey_category_id: category.id,
        display_order: 1,
        created_by: 0,
        updated_by: 0
      })

    Enum.each(traits, fn trait ->
      question =
        Repo.insert!(%SurveyQuestion{
          text: "Question about #{trait.trait_name}?",
          trait_id: trait.id,
          active: "1",
          display_order: 1,
          added_by: 0,
          modified_by: 0
        })

      Repo.insert!(%SurveyQuestionSurvey{
        survey_question_id: question.id,
        survey_id: survey.id,
        display_order: 1
      })
    end)

    survey
  end

  defp tag_child!(me_file, parent, name) do
    child = insert_trait!(nil, name, parent_trait_id: parent.id)
    insert_tag!(me_file, child, name)
  end
end
