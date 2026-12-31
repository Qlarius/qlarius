defmodule QlariusWeb.MeFileHTML do
  use QlariusWeb, :html

  alias Qlarius.YouData.QualityConfirmations
  alias Qlarius.YouData.TraitSearch
  alias QlariusWeb.Components.Targeting

  import QlariusWeb.SensitivityComponents

  embed_templates "me_file_html/*"

  def quality_entry(_quality, nil), do: nil

  def quality_entry(quality, %{id: id}), do: Map.get(quality || %{}, id)

  def tag_modal_mode(%{reasons: reasons}) when is_list(reasons) and reasons != [], do: "review"
  def tag_modal_mode(_), do: "edit"

  def open_confirmations(%{reasons: reasons}) when is_list(reasons) do
    conflicts =
      for %{check: :conflict, relationship_id: id} = reason <- reasons,
          Map.get(reason, :confirmable),
          is_integer(id),
          uniq: true,
          do: id

    count? = Enum.any?(reasons, &(&1.check == :count && Map.get(&1, :confirmable)))
    %{conflicts: conflicts, count: count?}
  end

  def open_confirmations(_), do: %{conflicts: [], count: false}

  def confirmable_quality?(quality) do
    %{conflicts: conflicts, count: count?} = open_confirmations(quality)
    conflicts != [] or count?
  end

  # A held confirmation can be confirmed again. That refreshes its date.
  def confirm_action?(quality) do
    confirmable_quality?(quality) or held_confirmation?(quality)
  end

  def confirm_accuracy(me_file_id, parent_id, quality) do
    open = open_confirmations(quality)
    held = held_confirmations(quality)

    {source, after_confirm} =
      cond do
        open.conflicts != [] or open.count -> {open, :close}
        held.conflicts != [] or held.count -> {held, :stay}
        true -> {nil, :close}
      end

    case source do
      nil ->
        :error

      %{conflicts: conflicts, count: count?} ->
        results = apply_confirmations(me_file_id, parent_id, conflicts, count?)
        if :ok in results, do: {:ok, after_confirm}, else: :error
    end
  end

  def held_confirmations(%{reasons: reasons}) when is_list(reasons) do
    conflicts =
      for %{check: :confirmed, withdraw_kind: "conflict", withdraw_ids: ids} <- reasons,
          id <- List.wrap(ids),
          is_integer(id),
          uniq: true,
          do: id

    count? = Enum.any?(reasons, &(&1.check == :confirmed && &1.withdraw_kind == "count"))
    %{conflicts: conflicts, count: count?}
  end

  def held_confirmations(_), do: %{conflicts: [], count: false}

  defp held_confirmation?(quality) do
    %{conflicts: conflicts, count: count?} = held_confirmations(quality)
    conflicts != [] or count?
  end

  defp apply_confirmations(me_file_id, parent_id, conflicts, count?) do
    []
    |> then(fn acc ->
      if conflicts == [] do
        acc
      else
        [
          QualityConfirmations.confirm_ids(me_file_id, "conflict", Enum.join(conflicts, ","))
          | acc
        ]
      end
    end)
    |> then(fn acc ->
      if count?,
        do: [QualityConfirmations.confirm(me_file_id, "count", parent_id) | acc],
        else: acc
    end)
  end

  defp confirmed_warning_tone(%{
         check: :confirmed,
         withdraw_kind: "count",
         concern_status: status
       })
       when status in [:red, :yellow],
       do: status

  defp confirmed_warning_tone(_), do: nil

  defp conflict_reasons(%{reasons: reasons}) when is_list(reasons) do
    Enum.filter(reasons, &(&1.check == :conflict))
  end

  defp conflict_reasons(_), do: []

  defp conflict_tone(quality) do
    if Enum.any?(conflict_reasons(quality), &(&1.status == :red)), do: "red", else: "yellow"
  end

  defp conflict_advice(quality), do: conflict_advice_for(conflict_tone(quality))

  # The active conflict block already shows this sentence. A confirmed
  # conflict shows it once, in the color the warning had before confirm.
  defp confirmed_conflict_advice(quality) do
    if conflict_reasons(quality) == [] and confirmed_conflict_reasons(quality) != [] do
      conflict_advice_for(confirmed_conflict_tone(quality))
    end
  end

  defp confirmed_conflict_tone(quality) do
    if Enum.any?(confirmed_conflict_reasons(quality), &(&1.concern_status == :red)),
      do: "red",
      else: "yellow"
  end

  defp confirmed_conflict_reasons(quality) do
    quality
    |> other_quality_reasons()
    |> Enum.filter(&(&1.check == :confirmed && &1.withdraw_kind == "conflict"))
  end

  defp conflict_advice_for("red") do
    "Many marketers may be skeptical of this tag and exclude it from their audience builds and sponsorship offers."
  end

  defp conflict_advice_for(_tone) do
    "Some marketers may have low confidence in this tag and exclude it from their audience builds and sponsorship offers."
  end

  defp confirm_hint do
    "Edit to update, or Confirm if truly accurate."
  end

  defp issue_rows(quality, trait_in_edit) do
    conflict_rows =
      for tag <- conflict_tags(quality) do
        %{
          tone: tag.tone,
          label: conflict_label(tag.tone),
          chip: conflict_chip(tag, trait_in_edit),
          text: Enum.join(tag.reasons, " ")
        }
      end

    other_rows =
      for reason <- warning_reasons(quality) do
        %{
          tone: quality_reason_tone(reason),
          label: quality_reason_label(reason),
          chip: nil,
          text: reason.text,
          prerequisite_editor: Map.get(reason, :prerequisite_editor)
        }
      end

    Enum.sort_by(conflict_rows ++ other_rows, &(&1.tone != "red"))
  end

  defp conflict_chip(tag, trait_in_edit) do
    cond do
      tag.parent_id != trait_in_edit.id ->
        tag.parent <> if(tag.value != "", do: ": " <> tag.value, else: "")

      show_same_tag_conflict_value?(tag, trait_in_edit) ->
        tag.value

      true ->
        nil
    end
  end

  defp issues_tone(rows) do
    if Enum.any?(rows, &(&1.tone == "red")), do: "red", else: "yellow"
  end

  defp issues_title(rows) do
    count = length(rows)
    noun = if count == 1, do: "issue", else: "issues"
    action = if issues_tone(rows) == "red", do: "fix", else: "consider"
    "#{count} #{noun} to #{action}"
  end

  defp warning_reasons(quality) do
    quality
    |> other_quality_reasons()
    |> Enum.filter(&(&1.status in [:red, :yellow]))
  end

  # Review mode lists warnings in the issues panel, so only notes stay here.
  defp notice_reasons(quality, "review") do
    quality
    |> other_quality_reasons()
    |> Enum.reject(&(&1.status in [:red, :yellow]))
  end

  defp notice_reasons(quality, _mode), do: other_quality_reasons(quality)

  defp conflict_label("red"), do: "Conflict"
  defp conflict_label(_tone), do: "Unusual combination"

  defp quality_reason_label(%{check: :count, confirmable: true, status: :red}),
    do: "Too many values"

  defp quality_reason_label(%{check: :count, confirmable: true}), do: "Above recommended"
  defp quality_reason_label(%{check: :count}), do: "Fewer values"
  defp quality_reason_label(%{check: :exclusive}), do: "Exclusive answer"
  defp quality_reason_label(%{check: :expired}), do: "Out of date"
  defp quality_reason_label(%{check: :stale}), do: "Needs refresh"
  defp quality_reason_label(%{check: :requires}), do: "Related tag"
  defp quality_reason_label(%{check: :prerequisite}), do: "Missing prerequisite"
  defp quality_reason_label(%{check: check}) when check in [:unripe, :ripen], do: "Ripening"
  defp quality_reason_label(%{check: :confirmed}), do: "Confirmed"
  defp quality_reason_label(_), do: "Note"

  attr :editor, :map, required: true

  defp prerequisite_link(assigns) do
    ~H"""
    <.link
      :if={@editor}
      navigate={~p"/me_file_builder?view=index&trait_id=#{@editor.id}"}
      class="link link-hover text-sm"
    >
      Review {@editor.name}
    </.link>
    """
  end

  defp quality_reason_tone(%{check: :confirmed}), do: "green"
  defp quality_reason_tone(%{status: :red}), do: "red"
  defp quality_reason_tone(%{status: :yellow}), do: "yellow"
  defp quality_reason_tone(_), do: "green"

  defp notice_icon_name(%{check: check}) when check in [:unripe, :ripen], do: "hero-clock-mini"
  defp notice_icon_name(%{check: :confirmed}), do: "hero-check-circle-mini"
  defp notice_icon_name(%{status: :red}), do: "hero-exclamation-circle-mini"
  defp notice_icon_name(%{status: :yellow}), do: "hero-exclamation-triangle-mini"
  defp notice_icon_name(_), do: "hero-information-circle-mini"

  defp conflict_icon_name("red"), do: "hero-exclamation-circle-mini"
  defp conflict_icon_name(_tone), do: "hero-exclamation-triangle-mini"

  defp show_same_tag_conflict_value?(tag, trait_in_edit) do
    tag.parent_id == trait_in_edit.id and
      tag.value != "" and
      not Enum.any?(tag.reasons, &String.contains?(&1, tag.value))
  end

  defp conflict_tags(quality) do
    quality
    |> conflict_reasons()
    |> Enum.group_by(& &1.tag.parent_id)
    |> Enum.map(fn {id, reasons} ->
      tags = Enum.map(reasons, & &1.tag)

      values =
        tags
        |> Enum.map(& &1.value)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      texts =
        reasons
        |> Enum.map(& &1.text)
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.uniq()
        |> collapse_repeated_reasons()

      items =
        reasons
        |> Enum.map(&%{text: &1.text, relationship_id: &1.relationship_id})
        |> Enum.uniq_by(& &1.relationship_id)

      %{
        parent_id: id,
        parent: hd(tags).parent,
        value: Enum.join(values, " · "),
        reasons: texts,
        items: items,
        tone: if(Enum.any?(reasons, &(&1.status == :red)), do: "red", else: "yellow")
      }
    end)
  end

  # Notes written once per answer ("can't be combined with \"Lager\"") say the
  # same thing. Keep the wording they share and drop the answer already on the tag.
  defp collapse_repeated_reasons(texts) when length(texts) < 2, do: texts

  defp collapse_repeated_reasons(texts) do
    shapes = Enum.map(texts, &String.replace(&1, ~r/"[^"]*"/, "\"\""))

    if Enum.uniq(shapes) |> length() == 1 do
      [shared_reason(texts)]
    else
      texts
    end
  end

  defp shared_reason([first | _] = texts) do
    quotes =
      ~r/"([^"]*)"/
      |> Regex.scan(first, capture: :all_but_first)
      |> List.flatten()

    varying =
      Enum.reject(quotes, fn quoted ->
        Enum.all?(texts, &String.contains?(&1, "\"#{quoted}\""))
      end)

    varying
    |> Enum.sort_by(&String.length/1, :desc)
    |> Enum.reduce(first, fn quoted, acc -> String.replace(acc, "\"#{quoted}\"", "") end)
    |> String.replace(~r/[ ]{2,}/, " ")
    |> String.replace(~r/with\s+\(([^)]+)\)/, "with \\1")
    |> String.trim()
  end

  defp other_quality_reasons(%{reasons: reasons}) when is_list(reasons) do
    Enum.reject(reasons, &(&1.check == :conflict))
  end

  defp other_quality_reasons(_), do: []

  defp confirmed_on(%DateTime{} = at, timezone) do
    zone =
      if is_binary(timezone) and timezone != "",
        do: timezone,
        else: Qlarius.Timezones.default()

    shifted =
      case DateTime.shift_zone(at, zone) do
        {:ok, local} -> local
        _ -> at
      end

    Calendar.strftime(shifted, "%b %-d, %Y")
  end

  defp confirmed_on(_, _), do: nil

  defp withdraw_ids(%{withdraw_kind: "count"}, %{id: id}), do: id

  defp withdraw_ids(%{withdraw_ids: ids}, _trait) when is_list(ids), do: Enum.join(ids, ",")

  defp withdraw_ids(_, _), do: nil

  def progress_bar_color(percentage) do
    cond do
      percentage == 100.0 -> "bg-green-500"
      percentage > 0 -> "bg-orange-500"
      true -> "bg-red-500"
    end
  end

  def badge_color(percentage) do
    cond do
      percentage == 100.0 -> "bg-green-500 text-white"
      percentage > 0 -> "bg-orange-500 text-white"
      true -> "bg-red-500 text-white"
    end
  end

  attr :trait_count, :integer, required: true

  def tag_and_trait_count_badges(assigns) do
    ~H"""
    <div class="flex gap-4 mb-6">
      <div class="bg-youdata-300/80 dark:bg-youdata-800/80 text-base-content px-4 py-2 font-medium rounded-lg text-sm border border-youdata-300 dark:border-youdata-500">
        {@trait_count} tags
      </div>
    </div>
    """
  end

  attr :rows, :list, required: true

  defp tag_issues(assigns) do
    assigns = assign(assigns, :tone, issues_tone(assigns.rows))

    ~H"""
    <section class={["tag-issues", "tag-issues--#{@tone}"]} aria-label="Tag issues">
      <div class="tag-issues__head">
        <.icon name={conflict_icon_name(@tone)} class="tag-issues__icon h-4 w-4 shrink-0" />
        <span class="tag-issues__title">{issues_title(@rows)}</span>
      </div>
      <ul class="tag-issues__list">
        <li :for={row <- @rows} class={["tag-issues__item", "tag-issues__item--#{row.tone}"]}>
          <span
            class={"trait-signal trait-signal--inline trait-signal--#{row.tone}"}
            aria-hidden="true"
          ></span>
          <div class="tag-issues__content">
            <span class="tag-issues__label">{row.label}</span>
            <span :if={row.chip} class="tag-notice__chip">{row.chip}</span>
            <span class="tag-issues__text">{row.text}</span>
            <.prerequisite_link editor={Map.get(row, :prerequisite_editor)} />
          </div>
        </li>
      </ul>
      <div class="tag-issues__foot">
        <p class="tag-issues__impact">{conflict_advice_for(@tone)}</p>
      </div>
    </section>
    """
  end

  attr :trait_in_edit, :any, default: nil
  attr :me_file_id, :integer, required: true
  attr :selected_ids, :list, default: []
  attr :show_modal, :boolean, default: false
  attr :sensitivity_prompt, :atom, default: nil, doc: ":notice or :very_personal, shown first"
  attr :very_personal, :atom, default: nil, doc: "Builder's setting for Very personal suggestions"
  attr :show_delete_confirm, :boolean, default: false
  attr :show_skip_conflict, :boolean, default: false
  attr :show_empty_selection, :boolean, default: false
  attr :show_modal_skip, :boolean, default: false
  attr :zip_lookup_input, :string, default: ""
  attr :zip_lookup_trait, :any, default: nil
  attr :zip_lookup_valid, :boolean, default: false

  attr :current_values, :list,
    default: [],
    doc: "Values already on file, shown until a new zip is looked up"

  attr :zip_lookup_error, :string, default: nil
  attr :dual_pane, :boolean, default: false
  attr :show_expanded_tags, :boolean, default: false
  attr :highlight_ids, :list, default: [], doc: "Tag options ticked from a chat suggestion"
  attr :chat_note, :string, default: nil
  attr :quality, :map, default: nil
  attr :timezone, :string, default: nil
  attr :mode, :string, default: "edit"

  def tag_edit_modal(assigns) do
    assigns =
      assigns
      |> assign(:skip_child, modal_skip_child(assigns.trait_in_edit))
      |> assign(:edit_values, edit_tag_values(assigns))

    ~H"""
    <div
      class={[
        "modal modal-bottom md:modal-middle tag-edit-modal",
        @dual_pane && "modal-dual-pane",
        @show_modal && !@sensitivity_prompt && "modal-open"
      ]}
      aria-hidden={not @show_modal or @sensitivity_prompt != nil}
      inert={not @show_modal or @sensitivity_prompt != nil}
    >
      <div class="modal-backdrop tag-edit-modal__backdrop">
        <button type="button" phx-click="close_modal" aria-label="Close modal">
          close
        </button>
      </div>
      <div class="tag-edit-modal__box modal-box flex flex-col bg-base-100 p-0 overflow-hidden w-full max-w-4xl mx-auto border-x border-b border-base-content/10 md:border-t">
        <%!-- The tag being edited: same element as the Tags view, values update as boxes change --%>
        <div class="tag-edit-head shrink-0">
          <div class="flex items-center justify-between gap-3">
            <h3 class="tag-edit-head__title">
              {if @mode == "review", do: "Review tag", else: "Edit tag"}
            </h3>
            <button
              type="button"
              phx-click="close_modal"
              class="flex h-9 w-9 shrink-0 cursor-pointer items-center justify-center rounded-full bg-base-200 text-base-content/60 hover:text-base-content transition-colors"
              aria-label="Close"
            >
              <.icon name="hero-x-mark" class="h-5 w-5" />
            </button>
          </div>
          <div :if={@trait_in_edit} class="trait-tag-wrap tag-edit-tag">
            <.trait_signal :if={@edit_values != []} quality={@quality} />
            <div class="trait-tag trait-tag--wide" aria-live="polite">
              <span class="trait-tag__name">{@trait_in_edit.trait_name}</span>
              <span :if={@edit_values != []} class="trait-tag__values">
                {Enum.join(@edit_values, " · ")}
              </span>
              <span :if={@edit_values == []} class="trait-tag__empty">
                {if @trait_in_edit.input_type == "single_select_zip",
                  do: "Enter a zip code below.",
                  else: "Nothing selected yet."}
              </span>
            </div>
          </div>
          <.sensitivity_editor
            :if={@show_modal && @trait_in_edit}
            id={"tag-sensitivity-guide-#{@trait_in_edit.id}"}
            score={@trait_in_edit.sensitivity_score}
            very_personal={@very_personal}
          />
          <.tag_issues
            :if={@mode == "review" && @trait_in_edit && issue_rows(@quality, @trait_in_edit) != []}
            rows={issue_rows(@quality, @trait_in_edit)}
          />
          <div
            :if={@mode != "review" && @trait_in_edit && conflict_reasons(@quality) != []}
            class={["tag-conflicts", "tag-conflicts--#{conflict_tone(@quality)}"]}
          >
            <span
              class={"trait-signal trait-signal--inline trait-signal--#{conflict_tone(@quality)}"}
              aria-hidden="true"
            ></span>
            <span class="font-medium">Conflicting tags detected</span>
            <.popover
              id={"tag-conflicts-#{@trait_in_edit.id}"}
              placement="bottom-start"
              trigger_type="click"
              class="tag-conflicts__panel"
            >
              <:trigger>
                <button type="button" class="tag-conflicts__show">Show</button>
              </:trigger>
              <:content>
                <div class="tag-conflicts__tags">
                  <div :for={tag <- conflict_tags(@quality)} class="w-full">
                    <div class="trait-tag">
                      <span class="trait-tag__name">{tag.parent}</span>
                      <span :if={tag.value != ""} class="trait-tag__values">{tag.value}</span>
                      <span :for={text <- tag.reasons} class="tag-conflicts__reason">{text}</span>
                    </div>
                  </div>
                  <span class="tag-conflicts__reason">
                    {conflict_advice(@quality)}
                  </span>
                </div>
              </:content>
            </.popover>
          </div>
          <ul
            :if={
              @quality &&
                (notice_reasons(@quality, @mode) != [] || confirmed_conflict_advice(@quality))
            }
            class="tag-quality"
          >
            <li
              :for={reason <- notice_reasons(@quality, @mode)}
              class={[
                "tag-quality__item tag-notice",
                "tag-notice--#{quality_reason_tone(reason)}",
                confirmed_warning_tone(reason) && "tag-quality__item--warned"
              ]}
            >
              <div class="tag-notice__head">
                <span
                  :if={confirmed_warning_tone(reason)}
                  class={"trait-signal trait-signal--inline trait-signal--#{confirmed_warning_tone(reason)}"}
                  aria-hidden="true"
                ></span>
                <.icon
                  :if={!confirmed_warning_tone(reason)}
                  name={notice_icon_name(reason)}
                  class="tag-notice__icon h-4 w-4 shrink-0"
                />
                <span class="tag-notice__label">{quality_reason_label(reason)}</span>
              </div>
              <span class="tag-quality__text tag-notice__body">{reason.text}</span>
              <.prerequisite_link editor={Map.get(reason, :prerequisite_editor)} />
              <div :if={reason.check == :confirmed} class="tag-notice__actions">
                <span class="tag-quality__confirmed">
                  Confirmed as accurate {confirmed_on(Map.get(reason, :confirmed_at), @timezone)}.
                </span>
                <button
                  :if={@mode == "review"}
                  type="button"
                  class="tag-quality__remove"
                  phx-click="withdraw_quality"
                  phx-value-kind={reason.withdraw_kind}
                  phx-value-id={withdraw_ids(reason, @trait_in_edit)}
                >
                  Remove confirmation
                </button>
              </div>
            </li>
            <li :if={confirmed_conflict_advice(@quality)} class="tag-quality__concern-row">
              <span
                class={"trait-signal trait-signal--inline trait-signal--#{confirmed_conflict_tone(@quality)}"}
                aria-hidden="true"
              ></span>
              <span class="tag-quality__concern">{confirmed_conflict_advice(@quality)}</span>
            </li>
          </ul>
          <p :if={@mode == "review" && confirm_action?(@quality)} class="tag-confirm-hint">
            {confirm_hint()}
          </p>
        </div>

        <%!-- Expandable content area --%>
        <%= if @trait_in_edit do %>
          <%!-- Question section --%>
          <div
            :if={@chat_note || @mode == "edit"}
            class="px-4 pb-4 bg-base-100 text-base-content/70 shrink-0 border-b border-base-300/40 dark:border-base-content/10"
          >
            <p :if={@mode == "edit" && @trait_in_edit.survey_question} class="text-lg">
              {Phoenix.HTML.raw(@trait_in_edit.survey_question.text)}
            </p>
            <p :if={@chat_note} class="tag-edit-chat-note">
              <.icon name="hero-sparkles" class="h-4 w-4 shrink-0" />
              <span>{@chat_note}</span>
            </p>

            <%!-- Toggle when a child has an answer or meta beyond the trait name --%>
            <.pill_join_selector
              :if={
                @mode == "edit" &&
                  @trait_in_edit.input_type != "single_select_zip" &&
                  Ecto.assoc_loaded?(@trait_in_edit.child_traits) &&
                  Enum.any?(@trait_in_edit.child_traits, &Targeting.tag_option_detail?/1)
              }
              label="Tag list view"
              class="mt-2"
            >
              <.pill_join_item
                active={!@show_expanded_tags}
                phx-click="set_tag_view"
                phx-value-expanded="false"
                aria-pressed={to_string(!@show_expanded_tags)}
              >
                Simple
              </.pill_join_item>
              <.pill_join_item
                active={@show_expanded_tags}
                phx-click="set_tag_view"
                phx-value-expanded="true"
                aria-pressed={to_string(@show_expanded_tags)}
              >
                Expanded
              </.pill_join_item>
            </.pill_join_selector>
          </div>
          <div
            :if={@mode == "review"}
            class="mt-auto shrink-0 border-t border-base-300 bg-base-200 px-6 py-4"
          >
            <div class="flex flex-row items-center justify-end gap-2">
              <button type="button" phx-click="close_modal" class="btn btn-lg btn-ghost rounded-full">
                Cancel
              </button>
              <button
                :if={confirm_action?(@quality)}
                type="button"
                phx-click="confirm_tag_accuracy"
                class="btn btn-lg btn-outline btn-success rounded-full"
              >
                Confirm
              </button>
              <button
                type="button"
                phx-click="begin_tag_edit"
                class="btn btn-lg btn-primary rounded-full"
              >
                Edit tag
              </button>
            </div>
          </div>
          <div
            :if={@mode == "edit"}
            id={"tag-option-filter-#{@trait_in_edit.id}"}
            phx-hook={Targeting.tag_option_filter?(@trait_in_edit) && "TagOptionFilter"}
            class="flex flex-col flex-1 min-h-0"
          >
            <Targeting.tag_option_search
              :if={Targeting.tag_option_filter?(@trait_in_edit)}
              id={"tag-option-search-#{@trait_in_edit.id}"}
              option_count={Targeting.tag_option_count(@trait_in_edit)}
            />
            <.form
              for={%{}}
              phx-change="sync_tag_selection"
              phx-submit="save_tags"
              class="flex flex-col flex-1 min-h-0"
            >
              <div
                id="tag-list-scroll-container"
                class="flex-1 overflow-y-auto p-4"
              >
                <input type="hidden" name="me_file_id" value={@me_file_id} />
                <input type="hidden" name="trait_id" value={@trait_in_edit.id} />
                <%!-- Zip: one quiet field with the pin inside; the place confirms below --%>
                <div :if={@trait_in_edit.input_type == "single_select_zip"} class="zip-entry">
                  <label for="zip-code-input" class="zip-entry__label">Zip code</label>
                  <div class={[
                    "zip-entry__field",
                    @zip_lookup_valid && "is-valid",
                    @zip_lookup_error && "is-error"
                  ]}>
                    <.icon name="hero-map-pin" class="zip-entry__pin h-5 w-5" />
                    <input
                      id="zip-code-input"
                      type="text"
                      name="zip_code_input"
                      value={@zip_lookup_input}
                      phx-change="lookup_zip_code"
                      maxlength="5"
                      pattern="[0-9]*"
                      inputmode="numeric"
                      enterkeyhint="done"
                      autocomplete="postal-code"
                      placeholder="00000"
                      data-1p-ignore="true"
                      data-lpignore="true"
                      data-form-type="other"
                      aria-describedby="zip-entry-status"
                      aria-invalid={to_string(@zip_lookup_error != nil)}
                      class="zip-entry__input"
                    />
                    <.icon
                      :if={@zip_lookup_valid}
                      name="hero-check-circle-solid"
                      class="zip-entry__ok h-6 w-6"
                    />
                  </div>

                  <div id="zip-entry-status" class="zip-entry__status" aria-live="polite">
                    <%= if @zip_lookup_trait && @zip_lookup_valid do %>
                      <p class="zip-entry__place">{@zip_lookup_trait.meta_1}</p>
                      <input type="hidden" name="child_trait_ids[]" value={@zip_lookup_trait.id} />
                    <% end %>
                    <p :if={@zip_lookup_error} class="zip-entry__error">
                      <.icon name="hero-exclamation-circle" class="h-4 w-4 shrink-0" />
                      {@zip_lookup_error}
                    </p>
                  </div>
                </div>
                <div
                  :if={
                    @trait_in_edit.input_type != "single_select_zip" &&
                      Ecto.assoc_loaded?(@trait_in_edit.child_traits) &&
                      @trait_in_edit.child_traits != []
                  }
                  class="py-0"
                >
                  <label
                    :for={child_trait <- tag_options_with_skip_last(@trait_in_edit.child_traits)}
                    data-tag-option-row
                    data-tag-option-text={Targeting.tag_option_search_text(child_trait)}
                    data-tag-option-pinned={Targeting.tag_option_pinned?(child_trait)}
                    class={[
                      "flex gap-3 [&:not(:last-child)]:border-b border-base-content/10 py-3.5 px-1 hover:bg-base-200/60 cursor-pointer",
                      @show_expanded_tags && "items-start",
                      !@show_expanded_tags && "items-center",
                      child_trait.id in @highlight_ids && "tag-option--from-chat",
                      Targeting.tag_option_initially_hidden?(
                        @trait_in_edit,
                        child_trait,
                        @selected_ids
                      ) && "hidden"
                    ]}
                  >
                    <input
                      :if={@trait_in_edit.input_type == "single_select"}
                      type="radio"
                      name="child_trait_ids[]"
                      value={child_trait.id}
                      id={"trait-#{child_trait.id}"}
                      checked={child_trait.id in @selected_ids}
                      class={["radio radio-primary w-6 h-6 shrink-0", @show_expanded_tags && "mt-1"]}
                    />
                    <input
                      :if={@trait_in_edit.input_type == "multi_select"}
                      type="checkbox"
                      name="child_trait_ids[]"
                      value={child_trait.id}
                      id={"trait-#{child_trait.id}"}
                      checked={child_trait.id in @selected_ids}
                      class={[
                        "checkbox checkbox-primary w-6 h-6 shrink-0",
                        @show_expanded_tags && "mt-1"
                      ]}
                    />
                    <div class="flex-1 min-w-0">
                      <div class="text-lg text-base-content font-medium break-words">
                        {child_trait.trait_name}
                        <span
                          :if={child_trait.id in @highlight_ids}
                          class="qai-suggestion__badge"
                        >
                          From chat
                        </span>
                      </div>
                      <div
                        :if={@show_expanded_tags && Targeting.tag_option_answer(child_trait) != ""}
                        class="text-sm text-base-content/60 mt-1 whitespace-normal break-words"
                      >
                        {Targeting.tag_option_answer(child_trait)}
                      </div>
                      <div
                        :if={@show_expanded_tags && Targeting.tag_option_meta(child_trait) != ""}
                        class="text-sm text-base-content/60 mt-1 whitespace-normal break-words"
                      >
                        {Targeting.tag_option_meta(child_trait)}
                      </div>
                    </div>
                  </label>
                </div>
              </div>

              <%!-- Footer + delete confirm strip (slides up behind the button bar) --%>
              <div class="relative shrink-0">
                <div
                  :if={@skip_child}
                  class={[
                    "grid transition-[grid-template-rows] duration-500 ease-out",
                    @show_skip_conflict && "grid-rows-[1fr]",
                    !@show_skip_conflict && "grid-rows-[0fr]"
                  ]}
                  aria-hidden={not @show_skip_conflict}
                >
                  <div class="overflow-hidden">
                    <div class={[
                      "border-t border-warning/60 bg-warning px-6 py-4 text-warning-content transition-transform duration-500 ease-out",
                      @show_skip_conflict && "translate-y-0",
                      !@show_skip_conflict && "translate-y-full"
                    ]}>
                      <p class="text-sm font-semibold">
                        Unable to save: "{@skip_child.trait_name}" cannot exist with other selections.
                      </p>
                    </div>
                  </div>
                </div>
                <div
                  class={[
                    "overflow-hidden transition-[max-height] duration-200 ease-out",
                    @show_delete_confirm && "max-h-28",
                    !@show_delete_confirm && "max-h-0"
                  ]}
                  aria-hidden={not @show_delete_confirm}
                >
                  <div class="bg-error text-error-content px-6 py-4 border-t border-error/60">
                    <p class="text-sm font-semibold mb-3">
                      Delete {length(@selected_ids)} selected tag value{if length(@selected_ids) == 1,
                        do: "",
                        else: "s"}?
                    </p>
                    <div class="flex flex-row gap-2 justify-end">
                      <button
                        type="button"
                        phx-click="cancel_delete_confirm"
                        class="btn btn-sm btn-ghost rounded-full text-error-content hover:bg-error-content/15"
                      >
                        Cancel
                      </button>
                      <button
                        type="button"
                        phx-click="confirm_delete_tags"
                        class="btn btn-sm rounded-full bg-error-content text-error hover:bg-error-content/90"
                      >
                        Delete
                      </button>
                    </div>
                  </div>
                </div>

                <p
                  :if={@show_empty_selection && @trait_in_edit.input_type != "single_select_zip"}
                  class="px-6 pt-3 text-sm font-medium text-error"
                >
                  Select at least one answer.
                </p>
                <div class="relative z-10 py-4 px-6 flex flex-row items-center justify-between gap-3 bg-base-200 border-t border-base-300">
                  <div class="shrink-0">
                    <button
                      :if={deletable_trait?(@trait_in_edit) && @selected_ids != []}
                      type="button"
                      phx-click="request_delete_confirm"
                      class={[
                        "btn btn-circle btn-lg btn-ghost text-error hover:bg-error/10",
                        @show_delete_confirm && "btn-active bg-error/10"
                      ]}
                      disabled={length(@selected_ids) == 0}
                      aria-label="Delete selected tag values"
                      aria-expanded={to_string(@show_delete_confirm)}
                    >
                      <.icon name="hero-trash" class="h-6 w-6" />
                    </button>
                  </div>
                  <div class="flex flex-row items-center gap-2 justify-end min-w-0">
                    <button
                      type="button"
                      phx-click="close_modal"
                      class="btn btn-lg btn-ghost rounded-full"
                    >
                      Cancel
                    </button>
                    <button
                      :if={@skip_child && @show_modal_skip}
                      type="button"
                      phx-click="skip_trait"
                      class="btn btn-lg btn-ghost rounded-full"
                    >
                      Skip
                    </button>
                    <button
                      type="submit"
                      class="btn btn-lg btn-primary rounded-full"
                      disabled={
                        (@trait_in_edit.input_type == "single_select_zip" && !@zip_lookup_valid) ||
                          empty_tag_selection?(@trait_in_edit, @selected_ids)
                      }
                    >
                      Save
                    </button>
                  </div>
                </div>
              </div>
            </.form>
          </div>
        <% else %>
          <div class="flex-1 flex items-center justify-center p-8">
            <div class="text-base-content/50">No trait selected</div>
          </div>
        <% end %>
      </div>
      <%!-- <pre :if={@trait_in_edit} class="py-4 overflow-auto max-h-96 whitespace-pre-wrap bg-base-200 rounded-lg p-4">{inspect(@trait_in_edit, pretty: true, width: 60)}</pre> --%>
    </div>
    <div
      :if={@show_modal && @sensitivity_prompt}
      role="dialog"
      aria-modal="true"
      aria-labelledby="sensitivity-notice-heading"
      phx-window-keydown="close_modal"
      phx-key="Escape"
      class="fixed inset-0 z-[9999] flex items-center justify-center bg-black/40 px-3 pt-[max(0.75rem,env(safe-area-inset-top))] pb-[max(0.75rem,env(safe-area-inset-bottom))] backdrop-blur-sm"
    >
      <.focus_wrap
        id="sensitivity-notice-panel"
        class="w-full max-w-sm max-h-full overflow-y-auto overscroll-contain rounded-2xl border border-base-300 bg-base-100 p-5 shadow-xl"
      >
        <div class="mb-3 flex items-center justify-between gap-2">
          <h2 id="sensitivity-notice-heading" class="text-sm font-medium text-base-content/70">
            {if @sensitivity_prompt == :very_personal,
              do: "Very personal tags",
              else: "A quick note about data sensitivity"}
          </h2>
          <button
            type="button"
            phx-click="close_modal"
            aria-label="Close notice"
            class="btn btn-circle btn-ghost shrink-0"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>
        <.very_personal_prompt :if={@sensitivity_prompt == :very_personal} />
        <.sensitivity_notice
          :if={@sensitivity_prompt == :notice}
          show_branding
          decline="close_modal"
        />
      </.focus_wrap>
    </div>
    """
  end

  attr :tag_search, :string, required: true
  attr :autofocus, :boolean, default: false
  attr :compact, :boolean, default: false
  attr :form_id, :string, default: "mefile-tag-search-form"
  attr :input_id, :string, default: "mefile-tag-search-input"
  attr :input_name, :string, default: "tag_search"
  attr :change_event, :string, default: "tag_search_changed"
  attr :clear_event, :string, default: "clear_tag_search"
  attr :placeholder, :string, default: nil
  attr :label, :string, default: "Search tags"
  attr :debounce, :string, default: nil

  def tag_search_input(assigns) do
    ~H"""
    <form
      id={@form_id}
      phx-change={@change_event}
      phx-submit={@change_event}
      class="flex-1 min-w-0 w-full"
    >
      <label class={[
        "input flex w-full items-center min-w-0 shadow-lg bg-base-100 dark:bg-base-200 border-base-300",
        @compact && "input-lg gap-3 rounded-full px-4",
        !@compact && "input-bordered input-md gap-2"
      ]}>
        <.icon
          name="hero-magnifying-glass"
          class={if(@compact, do: "opacity-50 shrink-0 h-5 w-5", else: "opacity-50 shrink-0 h-4 w-4")}
        />
        <input
          id={@input_id}
          type="text"
          name={@input_name}
          value={@tag_search}
          placeholder={@placeholder}
          inputmode="search"
          enterkeyhint="search"
          role="searchbox"
          autocomplete="off"
          aria-label={@label}
          autofocus={@autofocus}
          phx-debounce={@debounce}
          class={[
            "grow min-w-0 bg-transparent outline-none",
            @compact && "text-lg",
            !@compact && "text-base"
          ]}
        />
        <button
          :if={@tag_search != ""}
          type="button"
          phx-click={@clear_event}
          class={[
            "btn btn-ghost btn-circle shrink-0",
            @compact && "btn-sm",
            !@compact && "btn-xs"
          ]}
          aria-label="Clear search text"
        >
          <.icon name="hero-x-mark" class={if(@compact, do: "h-5 w-5", else: "h-4 w-4")} />
        </button>
      </label>
    </form>
    """
  end

  attr :tag_search, :string, required: true
  attr :tag_display_mode, :string, required: true
  attr :show_tag_search, :boolean, required: true
  attr :show_add_tags, :boolean, default: true
  attr :show_search, :boolean, default: true
  attr :show_view_modes, :boolean, default: true
  attr :search_toggle, :string, default: "toggle_tag_search"
  attr :search_change, :string, default: "tag_search_changed"
  attr :search_clear, :string, default: "clear_tag_search"
  attr :search_hide, :string, default: "hide_tag_search"
  attr :search_name, :string, default: "tag_search"
  attr :search_input_id, :string, default: "mefile-tag-search-input"
  attr :search_form_id, :string, default: "mefile-tag-search-form"
  attr :search_label, :string, default: "Search tags"
  attr :search_placeholder, :string, default: nil
  attr :search_debounce, :string, default: "250"

  def mefile_floating_toolbar(assigns) do
    ~H"""
    <div
      id="mefile-floating-toolbar"
      phx-hook="KeyboardLift"
      class="fixed right-4 bottom-[5.75rem] z-40 max-w-[calc(100vw-2rem)] pointer-events-none"
    >
      <div
        id="mefile-floating-toolbar-inner"
        phx-click-away={@show_search && @show_tag_search && @search_hide}
        class="flex flex-col items-end gap-2 pointer-events-auto"
      >
        <div
          :if={@show_search && @show_tag_search}
          id="mefile-tag-search-panel"
          class="w-full min-w-[16rem] max-w-[calc(100vw-2rem)]"
          phx-mounted={JS.dispatch("phx:focus", detail: %{id: @search_input_id})}
        >
          <.tag_search_input
            tag_search={@tag_search}
            compact={true}
            form_id={@search_form_id}
            input_id={@search_input_id}
            input_name={@search_name}
            change_event={@search_change}
            clear_event={@search_clear}
            placeholder={@search_placeholder}
            label={@search_label}
            debounce={@search_debounce}
          />
        </div>

        <div class="flex flex-row items-center justify-end gap-2">
          <%!-- One capsule: search, then the two views selected in a single tap --%>
          <div class="mefile-toolbar" role="group" aria-label="Tag tools">
            <button
              :if={@show_search}
              type="button"
              phx-click={@search_toggle}
              class={["mefile-toolbar__btn", @show_tag_search && "is-on"]}
              aria-label={@search_label}
              aria-expanded={to_string(@show_tag_search)}
            >
              <.icon name="hero-magnifying-glass" class="h-5 w-5" />
            </button>
            <span
              :if={@show_search && @show_view_modes}
              class="mefile-toolbar__sep"
              aria-hidden="true"
            ></span>
            <button
              :for={mode <- ~w(list tag)}
              :if={@show_view_modes}
              type="button"
              phx-click="set_tag_display_mode"
              phx-value-mode={mode}
              class={["mefile-toolbar__btn", @tag_display_mode == mode && "is-on"]}
              aria-label={"Show as #{tag_display_mode_label(mode)}"}
              aria-pressed={to_string(@tag_display_mode == mode)}
            >
              <.icon name={tag_display_mode_icon(mode)} class="h-5 w-5" />
            </button>
          </div>
          <.link
            :if={@show_add_tags}
            navigate={~p"/me_file_builder"}
            class="btn btn-primary rounded-full flex items-center gap-1 px-4 h-11 min-h-11 shadow-lg"
          >
            <.icon name="hero-plus" class="h-5 w-5" /> Add tags
          </.link>
        </div>
      </div>
    </div>
    """
  end

  attr :parent_traits, :list, required: true
  attr :tag_display_mode, :string, required: true
  attr :readonly, :boolean, default: false
  attr :skip_child_ids, :map, default: %{}
  attr :match_notes, :map, default: %{}
  attr :quality, :map, default: %{}
  attr :nudges, :map, default: %{}

  attr :bare, :boolean,
    default: false,
    doc: "Tags sit straight on the page (no card around them), so drop the card inset."

  def parent_traits_display(assigns) do
    assigns =
      assign(
        assigns,
        :inset_class,
        cond do
          assigns.bare -> nil
          assigns.readonly -> "p-4"
          true -> "px-4 pb-4"
        end
      )

    ~H"""
    <%= case @tag_display_mode do %>
      <% "list" -> %>
        <%!-- Label above value, no boxes: reads like Settings rows. Multiple values join with " · ". --%>
        <ul class="mefile-list">
          <li
            :for={
              {parent_trait_id, parent_trait_name, _parent_trait_display_order, tags_traits} <-
                @parent_traits
            }
            id={"trait-card-#{parent_trait_id}"}
            class={[
              "trait-card-animate mefile-row",
              !@readonly && editable_parent_trait?(parent_trait_name) && "mefile-row--editable"
            ]}
            phx-click={!@readonly && editable_parent_trait?(parent_trait_name) && "edit_tags"}
            phx-value-id={!@readonly && editable_parent_trait?(parent_trait_name) && parent_trait_id}
          >
            <div class="mefile-row__main">
              <.trait_signal
                :if={tags_traits != []}
                quality={Map.get(@quality, parent_trait_id)}
                inline
              />
              <div class="mefile-row__copy">
                <p class="mefile-row__label">{parent_trait_name}</p>
                <p :if={tags_traits != []} class="mefile-row__value">
                  {Enum.map_join(tags_traits, " · ", fn {_tag_id, tag_value, _order} -> tag_value end)}
                </p>
                <p
                  :if={tags_traits == []}
                  class="mefile-row__empty empty-trait-header-strobe"
                  style={"--animation-delay: #{rem(abs(parent_trait_id), 2000)}ms"}
                >
                  {QlariusWeb.Components.TraitComponents.empty_tag_tease_message()}
                </p>
                <p
                  :if={Map.get(@match_notes, parent_trait_id)}
                  class="trait-match"
                  title={Map.get(@match_notes, parent_trait_id)}
                >
                  {Map.get(@match_notes, parent_trait_id)}
                </p>
                <p :if={Map.get(@nudges, parent_trait_id)} class="trait-nudge">
                  {Map.get(@nudges, parent_trait_id)}
                </p>
              </div>
            </div>
            <%!-- Skip before the chevron, so the chevron stays the row's last mark --%>
            <.inline_skip_button
              :if={
                inline_skip_id(
                  @skip_child_ids,
                  parent_trait_id,
                  parent_trait_name,
                  tags_traits,
                  @readonly
                )
              }
              parent_trait_id={parent_trait_id}
              class="self-center"
            />
            <.trait_actions
              parent_trait_id={parent_trait_id}
              parent_trait_name={parent_trait_name}
              editable={!@readonly}
              nav_indicator={if(@readonly, do: "none", else: "chevron")}
              actions_class="flex shrink-0 self-center"
            />
          </li>
        </ul>
      <% _ -> %>
        <div class={["flex flex-row flex-wrap gap-3", @inset_class, @bare && "trait-tags--bare"]}>
          <.trait_tag
            :for={
              {parent_trait_id, parent_trait_name, _parent_trait_display_order, tags_traits} <-
                @parent_traits
            }
            parent_trait_id={parent_trait_id}
            parent_trait_name={parent_trait_name}
            tags_traits={tags_traits}
            editable={!@readonly}
            match_note={Map.get(@match_notes, parent_trait_id)}
            quality={Map.get(@quality, parent_trait_id)}
            nudge={Map.get(@nudges, parent_trait_id)}
            skip_trait_id={
              inline_skip_id(
                @skip_child_ids,
                parent_trait_id,
                parent_trait_name,
                tags_traits,
                @readonly
              )
            }
          />
        </div>
    <% end %>
    """
  end

  attr :parent_traits, :list, required: true
  attr :tag_display_mode, :string, required: true
  attr :tag_search, :string, default: ""
  attr :quality, :map, default: %{}
  attr :nudges, :map, default: %{}

  def survey_traits_display(assigns) do
    parent_traits = filter_parent_traits_by_search(assigns.parent_traits, assigns.tag_search)

    assigns =
      assigns
      |> assign(:parent_traits, parent_traits)
      |> assign(:skip_child_ids, skip_child_ids_for(parent_traits))

    ~H"""
    <div id="mefilebuilder-tags-display" phx-hook="AnimateTrait">
      <div
        :if={@parent_traits == [] and tag_search_active?(@tag_search)}
        class="text-center py-12 text-base-content/60"
      >
        <p>No tags match your search.</p>
      </div>
      <.traits_frame :if={@parent_traits != []} tag_display_mode={@tag_display_mode}>
        <.parent_traits_display
          parent_traits={@parent_traits}
          tag_display_mode={@tag_display_mode}
          skip_child_ids={@skip_child_ids}
          quality={@quality}
          nudges={@nudges}
          bare={@tag_display_mode != "list"}
        />
      </.traits_frame>
    </div>
    """
  end

  attr :tag_display_mode, :string, required: true
  slot :inner_block, required: true

  # List rows sit in a card; tags are objects already, so they sit on the page.
  def traits_frame(%{tag_display_mode: "list"} = assigns) do
    ~H"""
    <.surface_panel padding={false} class="youdata-card">{render_slot(@inner_block)}</.surface_panel>
    """
  end

  def traits_frame(assigns), do: ~H"{render_slot(@inner_block)}"

  attr :tag_display_map, :any, required: true
  attr :tag_display_mode, :string, required: true
  attr :tag_search, :string, default: ""
  attr :tag_search_epoch, :integer, default: 0
  attr :tag_status, :string, default: "all"
  attr :match_notes, :map, default: %{}
  attr :quality, :map, default: %{}
  attr :loading, :boolean, default: false

  def tags_display(assigns) do
    parents = Enum.flat_map(assigns.tag_display_map, fn {_category, parents} -> parents end)

    assigns = assign(assigns, :skip_child_ids, skip_child_ids_for(parents))

    ~H"""
    <div
      id="mefile-tags-display"
      phx-hook="AnimateTrait"
      phx-key={@tag_search_epoch}
      class="flex flex-col gap-7"
    >
      <.tags_display_skeleton :if={@loading} tag_display_mode={@tag_display_mode} />
      <p :if={not @loading and filtering_query?(@tag_search)} class="mefile-filter-note">
        Filtered on "{@tag_search}".
      </p>
      <div
        :if={
          not @loading and Enum.empty?(@tag_display_map) and
            (tag_search_active?(@tag_search) or @tag_status != "all")
        }
        class="text-center py-12 text-base-content/60"
      >
        <p>
          {if tag_search_active?(@tag_search),
            do: "No tags match your search.",
            else: "No tags to show."}
        </p>
      </div>
      <section
        :for={{{_id, name, _display_order}, parent_traits} <- @tag_display_map}
        :if={not @loading}
        class="mefile-category"
      >
        <div class="mefile-category__head">
          <h2>{name}</h2>
          <span>
            <% tag_count = length(parent_traits) %>
            {tag_count} {plural_tag_word(tag_count)}
          </span>
        </div>
        <.traits_frame tag_display_mode={@tag_display_mode}>
          <.parent_traits_display
            parent_traits={parent_traits}
            tag_display_mode={@tag_display_mode}
            skip_child_ids={@skip_child_ids}
            match_notes={@match_notes}
            quality={@quality}
            bare={@tag_display_mode != "list"}
          />
        </.traits_frame>
      </section>
    </div>
    """
  end

  @list_skeleton_sections [
    {"w-28", "w-12", [{"w-24", "w-36"}, {"w-36", "w-52"}, {"w-28", "w-44"}, {"w-32", "w-28"}]},
    {"w-36", "w-12", [{"w-40", "w-48"}, {"w-24", "w-32"}, {"w-32", "w-40"}]},
    {"w-24", "w-10", [{"w-28", "w-44"}, {"w-36", "w-32"}]}
  ]

  @tag_skeleton_sections [
    {"w-28", "w-12",
     [{"w-16", "w-12"}, {"w-24", "w-20"}, {"w-28", "w-36"}, {"w-20", "w-28"}, {"w-32", "w-24"}]},
    {"w-36", "w-12", [{"w-28", "w-32"}, {"w-20", "w-16"}, {"w-36", "w-40"}, {"w-24", "w-28"}]},
    {"w-24", "w-10", [{"w-24", "w-20"}, {"w-32", "w-36"}, {"w-20", "w-24"}]}
  ]

  attr :tag_display_mode, :string, required: true

  def tags_display_skeleton(%{tag_display_mode: "list"} = assigns) do
    assigns = assign(assigns, :sections, @list_skeleton_sections)

    ~H"""
    <div
      id="mefile-tags-skeleton"
      data-skeleton-mode="list"
      class="flex flex-col gap-7"
      aria-busy="true"
      aria-label="Loading tags"
    >
      <section :for={{head_w, count_w, rows} <- @sections} class="mefile-category" aria-hidden="true">
        <div class="mefile-category__head">
          <div class={["skeleton h-5", head_w]}></div>
          <div class={["skeleton h-3.5", count_w]}></div>
        </div>
        <.surface_panel padding={false} class="youdata-card youdata-card--skeleton">
          <ul class="mefile-list">
            <li :for={{label_w, value_w} <- rows} class="mefile-row">
              <div class="mefile-row__main">
                <span class="skeleton mt-1.5 block size-2 rounded-full"></span>
                <div class="mefile-row__copy">
                  <div class={["skeleton h-4 max-w-full", label_w]}></div>
                  <div class={["skeleton mt-1.5 h-3.5 max-w-full", value_w]}></div>
                </div>
              </div>
              <span class="skeleton h-4 w-3 shrink-0 self-center rounded-sm opacity-45"></span>
            </li>
          </ul>
        </.surface_panel>
      </section>
    </div>
    """
  end

  def tags_display_skeleton(assigns) do
    assigns = assign(assigns, :sections, @tag_skeleton_sections)

    ~H"""
    <div
      id="mefile-tags-skeleton"
      data-skeleton-mode="tag"
      class="flex flex-col gap-7"
      aria-busy="true"
      aria-label="Loading tags"
    >
      <section :for={{head_w, count_w, tags} <- @sections} class="mefile-category" aria-hidden="true">
        <div class="mefile-category__head">
          <div class={["skeleton h-5", head_w]}></div>
          <div class={["skeleton h-3.5", count_w]}></div>
        </div>
        <div class="flex flex-row flex-wrap gap-3 trait-tags--bare">
          <div :for={{title_w, value_w} <- tags} class="trait-tag-stack">
            <div class="trait-tag-wrap">
              <div class="trait-tag trait-tag--skeleton">
                <span class="flex items-center gap-1.5">
                  <span class={["skeleton block h-4 max-w-full", title_w]}></span>
                  <span class="skeleton block h-3 w-2 shrink-0 rounded-sm opacity-45"></span>
                </span>
                <span class={["skeleton mt-1.5 block h-3.5 max-w-full", value_w]}></span>
              </div>
            </div>
          </div>
        </div>
      </section>
    </div>
    """
  end

  @doc """
  Filters the me-file tag map with the same rules as Builder search, and only
  against traits already on the map.

  A query word hits a topic name, a displayed tag value, a meta tag, a search
  term on one of those, or the category name. Words under 3 characters are
  not a search. A topic-name hit is listed before a tag-value hit, which is
  listed before a meta tag, which is listed before a search term. The full
  parent entry is kept. Categories with no matching parents are omitted.
  `search_match_notes/3` cites a meta tag or search term when that is why the
  topic is here and the query is not already on the card.
  """
  def filter_parent_traits_by_search(parent_traits, search, terms \\ %{})

  def filter_parent_traits_by_search(parent_traits, search, _terms) when search in [nil, ""],
    do: parent_traits

  def filter_parent_traits_by_search(parent_traits, search, terms) do
    case TraitSearch.tokenize(search) do
      {:error, :empty_query} -> parent_traits
      {:ok, tokens} -> select_matching_parents(parent_traits, tokens, terms, nil)
    end
  end

  @doc """
  Keeps parents whose integrity status is green, yellow, or red.
  "confirmed" keeps a green tag whose green comes from an override.
  "neutral" keeps a skip and any tag with no color. "all" leaves the map
  alone. Categories left with nothing are dropped.
  """
  def filter_tag_map_by_status(tag_categories, status, quality \\ %{})

  def filter_tag_map_by_status(tag_categories, status, _quality)
      when status in [nil, "", "all"] do
    normalize_tag_categories(tag_categories)
  end

  def filter_tag_map_by_status(tag_categories, "neutral", quality) do
    filter_parents(tag_categories, &neutral_parent?(&1, quality))
  end

  def filter_tag_map_by_status(tag_categories, "confirmed", quality) do
    filter_parents(tag_categories, &confirmed_parent?(&1, quality))
  end

  def filter_tag_map_by_status(tag_categories, status, quality)
      when status in ["green", "yellow", "red"] do
    status = String.to_existing_atom(status)
    filter_parents(tag_categories, &parent_status?(&1, status, quality))
  end

  @doc """
  Status pills worth showing. A color appears only when at least one tag has
  it, and the check appears when a green tag is green because of an override.
  The selector itself stays hidden when every tag shares one status,
  including a file that is entirely green with no overrides.
  """
  def visible_tag_statuses(tag_categories, quality \\ %{}) do
    present =
      ~w(green confirmed yellow red neutral)
      |> Enum.filter(&(tag_status_count(tag_categories, &1, quality) > 0))

    if length(present) > 1, do: ["all" | present], else: []
  end

  defp tag_status_count(tag_categories, status, quality) do
    tag_categories
    |> filter_tag_map_by_status(status, quality)
    |> Enum.reduce(0, fn {_category, parents}, count -> count + length(parents) end)
  end

  defp filter_parents(tag_categories, fun) do
    tag_categories
    |> normalize_tag_categories()
    |> Enum.map(fn {category, parents} ->
      {category, Enum.filter(parents, fun)}
    end)
    |> Enum.reject(fn {_category, parents} -> parents == [] end)
  end

  defp parent_status?({id, _name, _order, _tags}, status, quality) do
    match?(%{status: ^status}, Map.get(quality || %{}, id))
  end

  defp confirmed_parent?({id, _name, _order, _tags}, quality) do
    case Map.get(quality || %{}, id) do
      %{status: :green, reasons: reasons} when is_list(reasons) ->
        Enum.any?(reasons, &(&1.check == :confirmed))

      _ ->
        false
    end
  end

  defp neutral_parent?({id, _name, _order, _tags}, quality) do
    status =
      case Map.get(quality || %{}, id) do
        %{status: status} -> status
        _ -> nil
      end

    status not in [:green, :yellow, :red]
  end

  def filter_tag_map_by_search(tag_categories, search, terms \\ %{})

  def filter_tag_map_by_search(tag_categories, search, _terms) when search in [nil, ""],
    do: normalize_tag_categories(tag_categories)

  def filter_tag_map_by_search(tag_categories, search, terms) do
    categories = normalize_tag_categories(tag_categories)

    case TraitSearch.tokenize(search) do
      {:error, :empty_query} ->
        categories

      {:ok, tokens} ->
        categories
        |> Enum.map(fn {{_id, name, _order} = category, parent_traits} ->
          {category, select_matching_parents(parent_traits, tokens, terms, name)}
        end)
        |> Enum.reject(fn {_category, parent_traits} -> parent_traits == [] end)
    end
  end

  @doc """
  Match lines for a filtered tag map. A note is omitted when every query word
  already reads in the topic name or a displayed tag value. Otherwise a meta
  tag is cited ahead of a search term, and a category name only when nothing
  else matched.
  """
  def search_match_notes(_categories, search, _terms) when search in [nil, ""], do: %{}

  def search_match_notes(categories, search, terms) when is_list(categories) do
    case TraitSearch.tokenize(search) do
      {:error, :empty_query} ->
        %{}

      {:ok, tokens} ->
        categories
        |> Enum.flat_map(fn {{_id, category_name, _order}, parents} ->
          Enum.flat_map(parents, fn parent ->
            case search_match_note(parent, tokens, terms, category_name) do
              nil -> []
              note -> [{elem(parent, 0), note}]
            end
          end)
        end)
        |> Map.new()
    end
  end

  defp search_match_note({id, parent_name, _order, tags}, tokens, terms, category_name) do
    displayed = [parent_name | Enum.map(tags, fn {_id, value, _order} -> value end)]

    obvious? =
      Enum.all?(tokens, fn token ->
        Enum.any?(displayed, &TraitSearch.obvious?(token, &1))
      end)

    metas = texts_matching(collected_fields({id, tags}, terms, :metas), tokens)
    term_texts = texts_matching(collected_fields({id, tags}, terms, :terms), tokens)

    category_hit? =
      is_binary(category_name) and category_name != "" and
        Enum.any?(tokens, &TraitSearch.obvious?(&1, category_name))

    cond do
      obvious? -> nil
      metas != [] -> "Match: " <> Enum.join(metas, ", ")
      term_texts != [] -> "Match: " <> Enum.join(term_texts, ", ")
      category_hit? -> category_name
      true -> nil
    end
  end

  defp collected_fields({id, tags}, terms, key) do
    field_texts(terms, id, key) ++
      Enum.flat_map(tags, fn {child_id, _value, _order} -> field_texts(terms, child_id, key) end)
  end

  defp texts_matching(texts, tokens) do
    texts
    |> Enum.filter(fn text ->
      is_binary(text) and Enum.any?(tokens, &TraitSearch.obvious?(&1, text))
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp select_matching_parents(parent_traits, tokens, terms, category_name) do
    parent_traits
    |> Enum.with_index()
    |> Enum.filter(fn {parent, _index} ->
      parent_trait_matches_search?(parent, tokens, terms, category_name)
    end)
    |> Enum.sort_by(fn {parent, index} -> {-search_name_band(parent, tokens, terms), index} end)
    |> Enum.map(&elem(&1, 0))
  end

  defp normalize_tag_categories(tag_categories) when is_list(tag_categories), do: tag_categories

  defp normalize_tag_categories(tag_categories) when is_map(tag_categories) do
    tag_categories
    |> Map.to_list()
    |> Enum.sort_by(fn {{_id, name, display_order}, _parent_traits} -> [display_order, name] end)
  end

  defp parent_trait_matches_search?(parent, tokens, terms, category_name) do
    parent
    |> searchable_texts(terms, category_name)
    |> Enum.any?(fn text ->
      Enum.any?(tokens, &TraitSearch.obvious?(&1, text))
    end)
  end

  # Topic name, then a displayed tag value, then meta_1/meta_2/meta_3.
  # A search term or the category name still matches, and sorts after those.
  defp search_name_band({id, parent_name, _order, tags_traits}, tokens, terms) do
    metas =
      field_texts(terms, id, :metas) ++
        Enum.flat_map(tags_traits, fn {child_id, _value, _order} ->
          field_texts(terms, child_id, :metas)
        end)

    cond do
      Enum.any?(tokens, &TraitSearch.obvious?(&1, parent_name)) ->
        3

      Enum.any?(tags_traits, fn {_id, tag_value, _order} ->
        Enum.any?(tokens, &TraitSearch.obvious?(&1, tag_value))
      end) ->
        2

      Enum.any?(metas, fn meta -> Enum.any?(tokens, &TraitSearch.obvious?(&1, meta)) end) ->
        1

      true ->
        0
    end
  end

  defp searchable_texts({id, parent_name, _order, tags_traits}, terms, category_name) do
    child_texts =
      Enum.flat_map(tags_traits, fn {child_id, tag_value, _order} ->
        [tag_value | field_texts(terms, child_id, :terms)] ++ field_texts(terms, child_id, :metas)
      end)

    [parent_name, category_name | field_texts(terms, id, :terms)] ++
      field_texts(terms, id, :metas) ++ child_texts
  end

  # `%{id => %{terms: [...], metas: [...]}}` from the database, or a bare
  # term list `%{id => ["ceramics"]}` from a caller that has no meta tags.
  defp field_texts(terms, id, :terms) do
    case Map.get(terms, id) do
      %{terms: list} when is_list(list) -> list
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp field_texts(terms, id, :metas) do
    case Map.get(terms, id) do
      %{metas: list} when is_list(list) -> list
      _ -> []
    end
  end

  defp tag_search_active?(search) do
    search |> to_string() |> String.trim() != ""
  end

  # A query short of a real search still shows every tag, so the note stays off.
  defp filtering_query?(search) do
    match?({:ok, _}, search |> to_string() |> TraitSearch.tokenize())
  end

  @protected_trait_names ["Birthdate", "Age", "Sex (Bio)"]

  defp modal_skip_child(%{skip_exempt: true}), do: nil
  defp modal_skip_child(%{trait_name: name}) when name in @protected_trait_names, do: nil

  defp modal_skip_child(%{child_traits: children}) when is_list(children) do
    Enum.find(children, & &1.is_skipped_tag)
  end

  defp modal_skip_child(%{id: id}) when is_integer(id) do
    Qlarius.YouData.Traits.active_skipped_child(id)
  end

  defp modal_skip_child(_), do: nil

  defp tag_options_with_skip_last(children) when is_list(children) do
    {skipped, rest} = Enum.split_with(children, & &1.is_skipped_tag)
    Enum.sort_by(rest, & &1.display_order) ++ Enum.sort_by(skipped, & &1.id)
  end

  defp tag_options_with_skip_last(_), do: []

  defp skip_child_ids_for(parent_traits) when is_list(parent_traits) do
    parent_traits
    |> Enum.map(fn {id, _name, _order, _tags} -> id end)
    |> Qlarius.YouData.Traits.active_skipped_child_id_by_parent()
  end

  defp inline_skip_id(_ids, _parent_id, _name, tags, _readonly) when tags != [], do: nil

  defp inline_skip_id(_ids, _parent_id, name, _tags, _readonly)
       when name in @protected_trait_names,
       do: nil

  defp inline_skip_id(_ids, _parent_id, _name, _tags, true), do: nil

  defp inline_skip_id(ids, parent_id, _name, [], false) do
    Map.get(ids, parent_id)
  end

  defp deletable_trait?(%{trait_name: name}), do: editable_parent_trait?(name)
  defp deletable_trait?(_), do: false

  defp empty_tag_selection?(%{input_type: "single_select_zip"}, _ids), do: false
  defp empty_tag_selection?(_trait, ids), do: ids == []

  defp editable_parent_trait?(name), do: name not in @protected_trait_names

  @doc """
  Display values for one parent trait from a list of
  `{id, name, display_order, tags}` tuples (the tag map shape).
  """
  def parent_trait_values(parent_traits, parent_trait_id) do
    Enum.find_value(parent_traits, [], fn
      {^parent_trait_id, _name, _order, tags} -> Enum.map(tags, fn {_id, value, _} -> value end)
      _ -> nil
    end)
  end

  # Values for the tag at the top of the edit sheet, in option order.
  # Zip: a valid new lookup wins; otherwise the zip already on file.
  defp edit_tag_values(%{trait_in_edit: %{input_type: "single_select_zip"}} = assigns) do
    case assigns do
      %{zip_lookup_valid: true, zip_lookup_trait: %{} = zip} -> [zip.trait_name]
      _ -> Map.get(assigns, :current_values, [])
    end
  end

  defp edit_tag_values(%{trait_in_edit: %{child_traits: children}, selected_ids: ids})
       when is_list(children) do
    for child <- children, child.id in ids, do: child.trait_name
  end

  defp edit_tag_values(_assigns), do: []

  defp plural_tag_word(1), do: "tag"
  defp plural_tag_word(_), do: "tags"

  defp tag_display_mode_label("tag"), do: "Tags"
  defp tag_display_mode_label("list"), do: "List"
  defp tag_display_mode_label(_), do: "Tags"

  defp tag_display_mode_icon("tag"), do: "hero-tag"
  defp tag_display_mode_icon("list"), do: "hero-bars-3-bottom-left"
  defp tag_display_mode_icon(_), do: "hero-tag"
end
