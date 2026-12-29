defmodule QlariusWeb.Components.TargetingTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Qlarius.YouData.Traits.Trait
  alias QlariusWeb.Components.Targeting
  alias QlariusWeb.MeFileHTML

  test "trait_ids_from_params parses list and scalar ids" do
    assert Targeting.trait_ids_from_params(%{"trait_ids" => ["12", "34"]}) == [12, 34]
    assert Targeting.trait_ids_from_params(%{"trait_ids" => "12"}) == [12]
    assert Targeting.trait_ids_from_params(%{"trait_ids" => 12}) == [12]
    assert Targeting.trait_ids_from_params(%{}) == []
  end

  test "trait_ids_target? matches checkbox names" do
    assert Targeting.trait_ids_target?(["trait_ids"])
    assert Targeting.trait_ids_target?("trait_ids[]")
    refute Targeting.trait_ids_target?(["trait_group"])
    refute Targeting.trait_ids_target?(["search"])
  end

  describe "search-first tag option filtering" do
    test "tag_option_pinned?/1 marks exclusive and skip children" do
      assert Targeting.tag_option_pinned?(%Trait{is_exclusive: true, is_skipped_tag: false})
      assert Targeting.tag_option_pinned?(%Trait{is_exclusive: false, is_skipped_tag: true})
      refute Targeting.tag_option_pinned?(%Trait{is_exclusive: false, is_skipped_tag: false})
    end

    test "tag_option_initially_hidden?/3 hides only unselected non-pinned rows when filter is on" do
      filtered = %Trait{id: 1, input_type: "single_select", has_search_filter: true}
      unfiltered = %Trait{id: 2, input_type: "single_select", has_search_filter: false}

      regular = %Trait{id: 10, is_exclusive: false, is_skipped_tag: false}
      exclusive = %Trait{id: 11, is_exclusive: true, is_skipped_tag: false}
      skip = %Trait{id: 12, is_exclusive: true, is_skipped_tag: true}

      assert Targeting.tag_option_initially_hidden?(filtered, regular, [])
      refute Targeting.tag_option_initially_hidden?(filtered, regular, [10])
      refute Targeting.tag_option_initially_hidden?(filtered, exclusive, [])
      refute Targeting.tag_option_initially_hidden?(filtered, skip, [])
      refute Targeting.tag_option_initially_hidden?(unfiltered, regular, [])
    end

    test "tag_option_search/1 renders 2-char prompt with formatted option count" do
      html =
        render_component(&Targeting.tag_option_search/1,
          id: "tag-option-search-99",
          option_count: 1057
        )

      assert html =~ ~s|placeholder="Search (2+ characters)..."|
      assert html =~ "data-tag-option-prompt"
      assert html =~ "Type at least 2 characters to search 1,057 options."
      assert html =~ "data-tag-option-empty"
      assert html =~ "No matching options."
    end

    test "Edit tag modal hides regular unselected rows on open and keeps selected, exclusive, and skip rows visible" do
      parent = build_searchable_parent(true)

      html =
        render_component(&MeFileHTML.tag_edit_modal/1,
          me_file_id: 1,
          show_modal: true,
          trait_in_edit: parent,
          selected_ids: [102]
        )

      assert html =~ "Type at least 2 characters to search 4 options."

      assert row_hidden?(html, "Soybean Farming")
      refute row_hidden?(html, "Custom Computer Programming Services")
      refute row_hidden?(html, "Not currently working")
      refute row_hidden?(html, "Prefer not to say")

      assert row_pinned?(html, "Not currently working")
      assert row_pinned?(html, "Prefer not to say")
      refute row_pinned?(html, "Soybean Farming")
    end

    test "Edit tag modal without search filter renders all options visible" do
      parent = build_searchable_parent(false)

      html =
        render_component(&MeFileHTML.tag_edit_modal/1,
          me_file_id: 1,
          show_modal: true,
          trait_in_edit: parent,
          selected_ids: []
        )

      refute html =~ "data-tag-option-search"
      refute row_hidden?(html, "Soybean Farming")
      refute row_hidden?(html, "Custom Computer Programming Services")
    end

    test "Targeting trait group modal uses the same search-first initial state" do
      parent = build_searchable_parent(true)

      html =
        render_component(&Targeting.trait_group_modal/1,
          show_modal: true,
          parent_trait: parent,
          form: Phoenix.Component.to_form(%{}, as: :trait_group),
          selected_ids: [102]
        )

      assert html =~ "Type at least 2 characters to search 4 options."
      assert row_hidden?(html, "Soybean Farming")
      refute row_hidden?(html, "Custom Computer Programming Services")
      refute row_hidden?(html, "Not currently working")
      refute row_hidden?(html, "Prefer not to say")
    end
  end

  defp build_searchable_parent(has_search_filter) do
    %Trait{
      id: 100,
      trait_name: "Industry (NAICS)",
      input_type: "single_select",
      has_search_filter: has_search_filter,
      sensitivity_score: 0,
      survey_question: %{text: "Which best describes your industry?"},
      child_traits: [
        %Trait{
          id: 101,
          trait_name: "Soybean Farming",
          display_order: 1,
          is_exclusive: false,
          is_skipped_tag: false,
          survey_answer: nil
        },
        %Trait{
          id: 102,
          trait_name: "Custom Computer Programming Services",
          display_order: 2,
          is_exclusive: false,
          is_skipped_tag: false,
          survey_answer: nil
        },
        %Trait{
          id: 103,
          trait_name: "Not currently working",
          display_order: 3,
          is_exclusive: true,
          is_skipped_tag: false,
          survey_answer: nil
        },
        %Trait{
          id: 104,
          trait_name: "Prefer not to say",
          display_order: 4,
          is_exclusive: true,
          is_skipped_tag: true,
          survey_answer: nil
        }
      ]
    }
  end

  defp row_tag(html, label_text) do
    escaped = Regex.escape(label_text)

    case Regex.run(~r/<label\b[^>]*data-tag-option-text="#{escaped}"[^>]*>/, html) do
      [tag] -> tag
      nil -> flunk("could not find option row for #{inspect(label_text)}")
    end
  end

  defp row_hidden?(html, label_text) do
    html |> row_tag(label_text) |> String.contains?("hidden")
  end

  defp row_pinned?(html, label_text) do
    html |> row_tag(label_text) |> String.contains?("data-tag-option-pinned")
  end
end
