defmodule QlariusWeb.TagQualityLiveTest do
  use QlariusWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Qlarius.MeCPFixtures

  alias Qlarius.Accounts
  alias Qlarius.Repo
  alias Qlarius.YouData.MeFiles
  alias Qlarius.YouData.MeFiles.MeFileTag
  alias Qlarius.YouData.TraitRelationships
  alias Qlarius.YouData.Traits.Trait

  setup %{conn: conn} do
    trait = fn attrs ->
      Repo.insert!(
        struct(
          Trait,
          Map.merge(%{input_type: "text", display_order: 1, modified_by: 0, added_by: 0}, attrs)
        )
      )
    end

    trait.(%{id: 1, trait_name: "Sex"})
    trait.(%{id: 93, trait_name: "Age"})
    trait.(%{id: 3, parent_trait_id: 1, trait_name: "Male"})
    trait.(%{id: 200_093, parent_trait_id: 93, trait_name: "25-34"})

    {:ok, %{user: user}} =
      Accounts.register_new_user(%{
        alias: "quality-lv-#{System.unique_integer([:positive])}",
        date_of_birth: ~D[1990-01-01],
        sex_trait_id: 3,
        age_trait_id: 200_093
      })

    me_file = Repo.preload(user, :me_file).me_file
    me_file |> Ecto.Changeset.change(tag_display_mode: "tag") |> Repo.update!()

    hobbies = insert_category!("Money")

    income =
      hobbies
      |> insert_trait!("Zeltrane")
      |> Ecto.Changeset.change(%{input_type: "single_select", stale_days: 30, expired_days: 90})
      |> Repo.update!()
      |> survey_trait!("What is your Zeltrane?")

    high = insert_trait!(hobbies, "High", parent_trait_id: income.id)
    tag = insert_tag!(me_file, high, "High")

    added =
      Date.utc_today()
      |> Date.add(-120)
      |> NaiveDateTime.new!(~T[08:00:00])

    tag |> Ecto.Changeset.change(added_date: added) |> Repo.update!()

    brindle =
      hobbies
      |> insert_trait!("Brindle")
      |> Ecto.Changeset.change(%{
        input_type: "single_select",
        ripen_days: 1,
        nudge_text: "This helps you see more relevant offers"
      })
      |> Repo.update!()
      |> survey_trait!("What is your Brindle?")

    brindle_skip =
      hobbies
      |> insert_trait!("Prefer not to say", parent_trait_id: brindle.id)
      |> Ecto.Changeset.change(%{is_skipped_tag: true})
      |> Repo.update!()

    skip_tag = insert_tag!(me_file, brindle_skip, "Prefer not to say")

    skip_added =
      Date.utc_today()
      |> Date.add(-10)
      |> NaiveDateTime.new!(~T[08:00:00])

    skip_tag |> Ecto.Changeset.change(added_date: skip_added) |> Repo.update!()

    %{
      conn: log_in_user(conn, user),
      user: user,
      income: income,
      high: high,
      brindle: brindle
    }
  end

  test "home review count opens MeFile with red or yellow selected", ctx do
    {:ok, home, _html} = live(ctx.conn, ~p"/home")
    html = render_async(home)

    assert html =~ "to review"
    assert html =~ ~s(href="/me_file?status=red")

    {:ok, view, _html} = live(ctx.conn, ~p"/me_file?status=red")
    html = render_async(view)

    assert html =~ ~s(aria-label="Red")
    assert html =~ ~s(aria-pressed="true")
    assert html =~ "needs attention"
    assert html =~ "Zeltrane"
    refute html =~ "Brindle"
  end

  test "a stale tag shows a red light, the edit sheet explains it, and saving freshens it",
       ctx do
    me_file = Repo.preload(ctx.user, :me_file).me_file
    {:ok, view, _html} = live(ctx.conn, ~p"/me_file")
    html = render_async(view)

    assert html =~ "trait-signal--red"
    assert html =~ "Out of date. Saving confirms these values."
    refute html =~ conflict_advice_tail()

    view |> element("#trait-card-#{ctx.income.id}") |> render_click()
    html = render(view)
    assert html =~ "Review tag"
    assert html =~ "tag-edit-tag"
    assert html =~ "trait-signal--red"
    assert html =~ "Out of date. Saving confirms these values."
    refute html =~ conflict_advice_tail()
    refute html =~ ~s(name="child_trait_ids[])

    view |> element("button", "Edit tag") |> render_click()

    view
    |> form("form[phx-submit='save_tags']", %{
      "me_file_id" => me_file.id,
      "trait_id" => ctx.income.id,
      "child_trait_ids" => [ctx.high.id]
    })
    |> render_submit()

    html = render(view)
    refute html =~ "trait-signal--red"
    refute html =~ "Out of date"
    refute html =~ conflict_advice_tail()
    assert html =~ "trait-signal--green"

    saved =
      Repo.one!(
        from mt in MeFileTag,
          join: t in Trait,
          on: mt.trait_id == t.id,
          where: mt.me_file_id == ^me_file.id and t.parent_trait_id == ^ctx.income.id,
          select: mt.added_date
      )

    assert NaiveDateTime.diff(NaiveDateTime.utc_now(), saved, :second) < 120
  end

  test "builder results show the same red light", ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/me_file_builder?q=zeltrane")
    html = render_async(view)

    assert html =~ "trait-signal--red"
    assert html =~ "Needs attention: Out of date. Saving confirms these values."
  end

  test "an orphaned follow-up stays in MeFile until its saved answer is cleared", ctx do
    me_file = Repo.preload(ctx.user, :me_file).me_file
    category = insert_category!("Golf")
    activities = insert_trait!(category, "Activities") |> survey_trait!("What do you play?")
    golf = insert_trait!(category, "Golf", parent_trait_id: activities.id)

    handicap =
      category
      |> insert_trait!("Golf handicap")
      |> Ecto.Changeset.change(input_type: "single_select")
      |> Repo.update!()
      |> survey_trait!("What is your handicap?")

    answer = insert_trait!(category, "Under 20", parent_trait_id: handicap.id)

    skip =
      insert_trait!(category, "Prefer not to say", parent_trait_id: handicap.id)
      |> Ecto.Changeset.change(is_skipped_tag: true, is_exclusive: true)
      |> Repo.update!()

    assert {:ok, _} =
             TraitRelationships.create(%{
               trait_id: handicap.id,
               related_trait_id: golf.id,
               kind: "prerequisite"
             })

    insert_tag!(me_file, golf, "Golf")
    insert_tag!(me_file, answer, "Under 20")
    MeFiles.delete_mefile_tags(me_file.id, activities.id, [golf.id])

    card = "#trait-card-#{handicap.id}"
    {:ok, view, _} = live(ctx.conn, ~p"/me_file")
    render_async(view)
    assert has_element?(view, card, "Under 20")
    assert has_element?(view, ".trait-signal--red + #{card}")

    {:ok, review, _} = live(ctx.conn, ~p"/me_file?status=red")
    render_async(review)
    assert has_element?(review, card, "Under 20")
    review |> element(card) |> render_click()
    assert has_element?(review, ".tag-issues__item--red", "Missing prerequisite")

    assert has_element?(
             review,
             ".tag-issues a[href='/me_file_builder?view=index&trait_id=#{activities.id}']",
             "Review Activities"
           )

    review |> element("button", "Edit tag") |> render_click()
    assert has_element?(review, "#trait-#{answer.id}[checked]")

    review
    |> form("form[phx-submit='save_tags']", %{
      "me_file_id" => me_file.id,
      "trait_id" => handicap.id,
      "child_trait_ids" => [skip.id]
    })
    |> render_submit()

    refute has_element?(review, card)

    refute Repo.exists?(
             from tag in MeFileTag,
               where: tag.me_file_id == ^me_file.id and tag.trait_id == ^answer.id
           )
  end

  test "a skip fills the hole with the tag border, and the builder shows its nudge once it has ripened",
       ctx do
    {:ok, view, _html} = live(ctx.conn, ~p"/me_file")
    html = render_async(view)

    assert html =~ "trait-signal--neutral"
    refute html =~ "trait-signal--skipped"
    refute html =~ "This helps you see more relevant offers"

    {:ok, builder, _html} = live(ctx.conn, ~p"/me_file_builder?q=brindle")
    builder_html = render_async(builder)
    assert builder_html =~ "trait-signal--neutral"
    assert builder_html =~ "trait-nudge"
    assert builder_html =~ "This helps you see more relevant offers"
  end

  test "the edit sheet summarizes conflicts behind Show", ctx do
    sentence = conflict_advice(:red)

    category = insert_category!("Cannabis")

    formats =
      category
      |> insert_trait!("Formats")
      |> Ecto.Changeset.change(input_type: "multi_select")
      |> Repo.update!()
      |> survey_trait!("Which kinds do you use?")

    prerolls = insert_trait!(category, "Pre-rolls", parent_trait_id: formats.id)
    edibles = insert_trait!(category, "Edibles", parent_trait_id: formats.id)

    frequency =
      category
      |> insert_trait!("Frequency")
      |> survey_trait!("How often?")

    never = insert_trait!(category, "Never", parent_trait_id: frequency.id)
    me_file = Repo.preload(ctx.user, :me_file).me_file
    insert_tag!(me_file, prerolls, "Pre-rolls")
    insert_tag!(me_file, edibles, "Edibles")
    insert_tag!(me_file, never, "Never")

    for {child, name} <- [{prerolls, "Pre-rolls"}, {edibles, "Edibles"}] do
      {:ok, _link} =
        TraitRelationships.create(%{
          trait_id: child.id,
          related_trait_id: never.id,
          kind: "conflicts",
          note: "\"Never\" (Frequency) can't be combined with \"#{name}\" (Formats)."
        })
    end

    {:ok, view, _html} = live(ctx.conn, ~p"/me_file")
    render_async(view)
    view |> element("#trait-card-#{formats.id}") |> render_click()
    html = render(view)

    assert html =~ "Review tag"
    refute html =~ "Which kinds do you use?"
    assert html =~ "trait-signal--red"
    assert html =~ "Frequency"
    assert html =~ "Never"

    assert html =~
             "&quot;Never&quot; (Frequency) combined with Formats does not make sense."

    assert html =~ sentence
    assert html =~ confirm_hint()
    refute html =~ conflict_advice(:yellow)
    assert length(String.split(html, sentence)) == 2
    assert length(String.split(html, confirm_hint())) == 2
    assert html |> Floki.parse_document!() |> Floki.find(".tag-issues__item") |> length() == 1
    assert has_element?(view, "button", "Confirm")
    refute html =~ ~s(name="child_trait_ids[])
    refute html =~ ~s(class="tag-quality")

    view |> element("button", "Edit tag") |> render_click()
    html = render(view)
    assert html =~ "Edit tag"
    assert html =~ "Which kinds do you use?"
    assert html =~ "Save"
    assert html =~ ~s(name="child_trait_ids[])
    assert html =~ "Conflicting tags detected"
    assert html =~ sentence
    refute html =~ conflict_advice(:yellow)
    assert length(String.split(html, sentence)) == 2
    refute has_element?(view, "button", "Confirm")

    view |> element("button.btn-lg", "Cancel") |> render_click()
    view |> element("#trait-card-#{formats.id}") |> render_click()
    view |> element("button", "Confirm") |> render_click()
    view |> element("#trait-card-#{formats.id}") |> render_click()
    html = render(view)
    assert html =~ "trait-signal--green"
    assert html =~ "Confirmed as accurate"
    assert html =~ "Remove confirmation"
    assert html =~ sentence
    refute html =~ conflict_advice(:yellow)
    assert length(String.split(html, sentence)) == 2
    assert warning_signal?(html, "red")
    assert tag_signal?(html, "green")
    assert has_element?(view, "button", "Confirm")

    view |> element("button", "Confirm") |> render_click()
    html = render(view)
    assert html =~ "Review tag"
    assert html =~ "Confirmed as accurate"
    assert has_element?(view, "button", "Confirm")

    view |> element("button", "Edit tag") |> render_click()
    html = render(view)
    assert html =~ "Edit tag"
    assert html =~ sentence
    assert length(String.split(html, sentence)) == 2
    assert warning_signal?(html, "red")
    assert tag_signal?(html, "green")
    refute html =~ "Conflicting tags detected"

    view
    |> form("form[phx-submit='save_tags']", %{
      "me_file_id" => me_file.id,
      "trait_id" => formats.id,
      "child_trait_ids" => [prerolls.id, edibles.id]
    })
    |> render_submit()

    view |> element("#trait-card-#{formats.id}") |> render_click()
    html = render(view)
    refute html =~ "Confirmed as accurate"
    assert html =~ "trait-signal--red"
    assert html =~ "combined with Formats does not make sense"
  end

  test "review mode shows conflict warnings as text (not an extra tag card) for conflicts within the same tag",
       ctx do
    sentence = conflict_advice(:red)

    category = insert_category!("Body")

    goals =
      category
      |> insert_trait!("Body Condition Goals")
      |> Ecto.Changeset.change(%{
        input_type: "multi_select",
        ideal_min_tags: 1,
        ideal_max_tags: 4
      })
      |> Repo.update!()
      |> survey_trait!("What are your goals?")

    gain = insert_trait!(category, "Gain weight", parent_trait_id: goals.id)
    lose = insert_trait!(category, "Lose weight", parent_trait_id: goals.id)
    maintain = insert_trait!(category, "Maintain current weight", parent_trait_id: goals.id)
    stamina = insert_trait!(category, "Increase aerobic stamina", parent_trait_id: goals.id)
    flexibility = insert_trait!(category, "Increase flexibility", parent_trait_id: goals.id)

    me_file = Repo.preload(ctx.user, :me_file).me_file

    for child <- [gain, lose, maintain, stamina, flexibility] do
      insert_tag!(me_file, child, child.trait_name)
    end

    {:ok, _link} =
      TraitRelationships.create(%{
        trait_id: lose.id,
        related_trait_id: maintain.id,
        kind: "conflicts",
        note: "Weight goals are mutually exclusive"
      })

    {:ok, view, _html} = live(ctx.conn, ~p"/me_file")
    render_async(view)
    view |> element("#trait-card-#{goals.id}") |> render_click()
    html = render(view)

    assert html =~ "Review tag"
    assert html =~ "Weight goals are mutually exclusive"
    assert html =~ "5 values selected. 4 or fewer is recommended."
    assert html =~ sentence
    assert html =~ confirm_hint()
    refute html =~ conflict_advice(:yellow)
    assert length(String.split(html, sentence)) == 2
    assert length(String.split(html, confirm_hint())) == 2

    doc = Floki.parse_document!(html)
    assert Floki.find(doc, ".tag-issues") |> length() == 1
    assert Floki.text(Floki.find(doc, ".tag-issues__title")) =~ "2 issues to fix"
    assert Floki.find(doc, ".tag-issues__item") |> length() == 2
    assert Floki.find(doc, ".tag-issues--red") |> length() == 1
    assert Floki.text(Floki.find(doc, ".tag-issues__item--red .tag-issues__label")) =~ "Conflict"

    assert Floki.text(Floki.find(doc, ".tag-issues__item--yellow .tag-issues__label")) =~
             "Above recommended"

    assert Floki.find(doc, ".tag-confirm-hint") |> length() == 1
    assert Floki.find(doc, ".tag-issues .tag-confirm-hint") == []
    assert Floki.find(doc, ".tag-quality") == []
    assert Floki.find(doc, ".tag-issues .trait-tag") == []
  end

  test "soft conflicts include the yellow conflict advice in review and edit modes", ctx do
    sentence = conflict_advice(:yellow)

    category = insert_category!("Pets")

    pet_type =
      category
      |> insert_trait!("Pet Type")
      |> Ecto.Changeset.change(input_type: "single_select")
      |> Repo.update!()
      |> survey_trait!("What kind of pet?")

    dog = insert_trait!(category, "Dog", parent_trait_id: pet_type.id)

    walking =
      category
      |> insert_trait!("Dog Walking Frequency")
      |> Ecto.Changeset.change(input_type: "single_select")
      |> Repo.update!()
      |> survey_trait!("How often do you walk your dog?")

    never = insert_trait!(category, "Never", parent_trait_id: walking.id)

    me_file = Repo.preload(ctx.user, :me_file).me_file
    insert_tag!(me_file, dog, "Dog")
    insert_tag!(me_file, never, "Never")

    {:ok, _link} =
      TraitRelationships.create(%{
        trait_id: dog.id,
        related_trait_id: never.id,
        kind: "conflicts",
        severity: "soft"
      })

    {:ok, view, _html} = live(ctx.conn, ~p"/me_file")
    render_async(view)

    view |> element("#trait-card-#{pet_type.id}") |> render_click()
    html = render(view)

    assert html
           |> Floki.parse_document!()
           |> Floki.find(".tag-issues__title")
           |> Floki.text() =~ "1 issue to consider"

    assert html =~ "Review tag"
    assert html =~ "trait-signal--yellow"
    assert html =~ sentence
    refute html =~ conflict_advice(:red)
    assert length(String.split(html, sentence)) == 2

    view |> element("button", "Edit tag") |> render_click()
    html = render(view)

    assert html =~ "Edit tag"
    assert html =~ "Conflicting tags detected"
    assert html =~ sentence
    refute html =~ conflict_advice(:red)
    assert length(String.split(html, sentence)) == 2

    view |> element("button.btn-lg", "Cancel") |> render_click()
    view |> element("#trait-card-#{pet_type.id}") |> render_click()
    view |> element("button", "Confirm") |> render_click()
    view |> element("#trait-card-#{pet_type.id}") |> render_click()
    html = render(view)

    assert html =~ "Confirmed as accurate"
    assert html =~ sentence
    refute html =~ conflict_advice(:red)
    assert length(String.split(html, sentence)) == 2
    assert warning_signal?(html, "yellow")
    assert tag_signal?(html, "green")
    refute warning_signal?(html, "red")
    assert has_element?(view, "button", "Confirm")

    view |> element("button", "Edit tag") |> render_click()
    html = render(view)

    assert html =~ "Edit tag"
    assert html =~ sentence
    assert warning_signal?(html, "yellow")
    assert tag_signal?(html, "green")
  end

  test "a confirmed wide count keeps its warning color and Confirm", ctx do
    category = insert_category!("Trips")

    places =
      category
      |> insert_trait!("Places")
      |> Ecto.Changeset.change(%{input_type: "multi_select", ideal_max_tags: 1})
      |> Repo.update!()
      |> survey_trait!("Where do you go?")

    hawaii = insert_trait!(category, "Hawaii", parent_trait_id: places.id)
    europe = insert_trait!(category, "Europe", parent_trait_id: places.id)
    me_file = Repo.preload(ctx.user, :me_file).me_file
    insert_tag!(me_file, hawaii, "Hawaii")
    insert_tag!(me_file, europe, "Europe")

    {:ok, view, _html} = live(ctx.conn, ~p"/me_file")
    render_async(view)
    view |> element("#trait-card-#{places.id}") |> render_click()
    html = render(view)

    assert html =~ "Review tag"
    assert html =~ "1 or fewer is recommended."
    assert html =~ confirm_hint()
    assert tag_signal?(html, "yellow")
    refute warning_signal?(html, "yellow")

    view |> element("button", "Confirm") |> render_click()
    view |> element("#trait-card-#{places.id}") |> render_click()
    html = render(view)

    assert html =~ "Confirmed as accurate"
    assert html =~ "1 or fewer is recommended."
    assert html =~ confirm_hint()
    assert tag_signal?(html, "green")
    assert warning_signal?(html, "yellow")
    refute warning_signal?(html, "red")
    assert has_element?(view, "button", "Confirm")

    view |> element("button", "Confirm") |> render_click()
    html = render(view)
    assert html =~ "Review tag"
    assert html =~ "Confirmed as accurate"
    assert warning_signal?(html, "yellow")
    assert tag_signal?(html, "green")
  end

  test "requires warnings do not include the conflict advice", ctx do
    sentence = confirm_hint()

    category = insert_category!("Health")

    condition =
      category
      |> insert_trait!("Condition")
      |> Ecto.Changeset.change(input_type: "single_select")
      |> Repo.update!()
      |> survey_trait!("Do you have a condition?")

    yes = insert_trait!(category, "Yes", parent_trait_id: condition.id)

    medication =
      category
      |> insert_trait!("Medication")
      |> Ecto.Changeset.change(input_type: "single_select")
      |> Repo.update!()
      |> survey_trait!("Do you take medication?")

    me_file = Repo.preload(ctx.user, :me_file).me_file
    insert_tag!(me_file, yes, "Yes")

    {:ok, _link} =
      TraitRelationships.create(%{
        trait_id: condition.id,
        related_trait_id: medication.id,
        kind: "requires"
      })

    {:ok, view, _html} = live(ctx.conn, ~p"/me_file")
    render_async(view)
    view |> element("#trait-card-#{condition.id}") |> render_click()
    html = render(view)

    assert html =~ "Review tag"
    assert html =~ "Usually comes with"
    refute html =~ sentence
  end

  test "a tag with no warning opens ready to edit", ctx do
    category = insert_category!("Plain")

    parent =
      category
      |> insert_trait!("Plain Fact")
      |> Ecto.Changeset.change(input_type: "single_select")
      |> Repo.update!()
      |> survey_trait!("What is plain?")

    value = insert_trait!(category, "Yes", parent_trait_id: parent.id)
    me_file = Repo.preload(ctx.user, :me_file).me_file
    insert_tag!(me_file, value, "Yes")

    {:ok, view, _html} = live(ctx.conn, ~p"/me_file")
    render_async(view)
    view |> element("#trait-card-#{parent.id}") |> render_click()
    html = render(view)

    assert html =~ "Edit tag"
    assert html =~ "What is plain?"
    assert html =~ "Save"
    assert html =~ ~s(name="child_trait_ids[])
    refute html =~ "Review tag"
    refute has_element?(view, "button", "Confirm")
  end

  defp conflict_advice(:red) do
    "Many marketers may be skeptical of this tag and exclude it from their audience builds and sponsorship offers."
  end

  defp conflict_advice(:yellow) do
    "Some marketers may have low confidence in this tag and exclude it from their audience builds and sponsorship offers."
  end

  defp confirm_hint do
    "Edit to update, or Confirm if truly accurate."
  end

  defp conflict_advice_tail, do: confirm_hint()

  defp warning_signal?(html, tone) do
    html |> Floki.parse_document!() |> Floki.find(".tag-quality .trait-signal--#{tone}") != []
  end

  defp tag_signal?(html, tone) do
    html |> Floki.parse_document!() |> Floki.find(".tag-edit-tag .trait-signal--#{tone}") != []
  end
end
