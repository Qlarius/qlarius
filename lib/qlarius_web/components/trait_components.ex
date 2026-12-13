defmodule QlariusWeb.Components.TraitComponents do
  use Phoenix.Component

  import QlariusWeb.CoreComponents
  alias QlariusWeb.SensitivityComponents

  attr :parent_trait_id, :integer, required: true
  attr :parent_trait_name, :string, required: true
  attr :tags_traits, :list, default: []
  attr :extra_classes, :string, default: ""
  attr :clickable, :boolean, default: false
  attr :editable, :boolean, default: true
  attr :nav_indicator, :string, default: "edit", values: ["edit", "chevron", "none"]
  attr :skip_trait_id, :any, default: nil

  @protected_traits ["Birthdate", "Age", "Sex (Bio)"]

  attr :actions_class, :string, default: "ms-4 flex gap-3 shrink-0"

  def trait_actions(assigns) do
    assigns =
      assigns
      |> assign_new(:editable, fn -> true end)
      |> assign_new(:actions_class, fn -> "ms-4 flex gap-3 shrink-0" end)
      |> assign_new(:nav_indicator, fn -> "edit" end)

    ~H"""
    <div
      :if={@editable && !protected_trait_name?(@parent_trait_name) && @nav_indicator != "none"}
      class={@actions_class}
    >
      <%= if @nav_indicator == "chevron" do %>
        <span class="text-base-content/30 pointer-events-none" aria-hidden="true">
          <.icon name="hero-chevron-right" class="h-5 w-5" />
        </span>
      <% else %>
        <button
          type="button"
          class="text-base-content/20 hover:text-base-content/80 cursor-pointer"
          phx-click="edit_tags"
          phx-value-id={@parent_trait_id}
          aria-label={"Edit #{@parent_trait_name}"}
        >
          <.icon name="hero-pencil" class="h-5 w-5" />
        </button>
      <% end %>
    </div>
    """
  end

  # Soft outlined pill so Skip reads as its own control next to the row/
  # tag select target. Nested phx-click is handled by LiveView's closest
  # binding, so tapping Skip does not also fire edit_tags on the parent.
  attr :parent_trait_id, :integer, required: true
  attr :class, :any, default: nil

  def inline_skip_button(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="skip_parent_trait"
      phx-value-id={@parent_trait_id}
      class={["mefile-skip", @class]}
    >
      Skip
    </button>
    """
  end

  def trait_card(assigns) do
    assigns =
      assigns
      |> assign_new(:extra_classes, fn -> "" end)
      |> assign_new(:clickable, fn -> false end)
      |> assign_new(:editable, fn -> true end)
      |> assign_new(:nav_indicator, fn -> "edit" end)
      |> assign_new(:tags_traits, fn -> [] end)
      |> assign_new(:skip_trait_id, fn -> nil end)
      |> assign(:strobe_delay_ms, rem(abs(assigns.parent_trait_id), 2000))
      |> then(fn a ->
        a
        |> assign(
          :tap_to_edit?,
          a.clickable && a.editable && !protected_trait_name?(a.parent_trait_name)
        )
        |> assign(
          :show_inline_skip?,
          is_integer(a.skip_trait_id) && a.tags_traits == [] && a.editable &&
            !protected_trait_name?(a.parent_trait_name)
        )
      end)

    ~H"""
    <div
      id={"trait-card-#{@parent_trait_id}"}
      class={[
        "trait-card-animate rounded-lg border-x border-b bg-base-100 transition-shadow duration-300 ease-in-out",
        "border-youdata-200 dark:border-base-content/10",
        "flex h-full flex-col",
        @tap_to_edit? && "cursor-pointer hover:shadow-md hover:z-10 relative",
        @extra_classes
      ]}
      phx-click={@tap_to_edit? && "edit_tags"}
      phx-value-id={@tap_to_edit? && @parent_trait_id}
    >
      <div class="flex min-h-0 flex-1 flex-col overflow-hidden rounded-lg">
        <div
          class={[
            "border-t-4 text-base-content px-4 py-3 text-base font-bold leading-tight flex justify-between items-center shrink-0",
            "bg-base-300/50 dark:bg-base-700/45",
            @tags_traits == [] && "border-warning empty-trait-header-strobe",
            @tags_traits != [] && "border-youdata-500"
          ]}
          style={@tags_traits == [] && "--animation-delay: #{@strobe_delay_ms}ms"}
        >
          <span class={[
            "min-w-0 font-bold leading-tight",
            @tags_traits == [] && "text-base-content/65 dark:text-base-content/75",
            @tags_traits != [] && "text-youdata-800 dark:text-youdata-200"
          ]}>
            {@parent_trait_name}
          </span>
          <.trait_actions
            parent_trait_id={@parent_trait_id}
            parent_trait_name={@parent_trait_name}
            editable={@editable}
            nav_indicator={@nav_indicator}
          />
        </div>
        <div class={[
          "p-0 max-h-[245px] overflow-y-auto",
          @show_inline_skip? && "flex-1 space-y-1",
          !@show_inline_skip? && "space-y-1 pb-3"
        ]}>
          <div
            :for={{_tag_id, tag_value, _display_order} <- @tags_traits}
            class="mx-0 my-1 text-sm leading-snug text-base-content/85 [&:not(:last-child)]:border-b border-dashed border-base-content/20"
          >
            <div class="px-4 py-0.5 leading-tight">{tag_value}</div>
          </div>
          <div :if={@tags_traits == []} class="mx-0 my-1 text-sm leading-snug">
            <div class="px-4 py-0.5 italic text-base-content/40 leading-tight">
              {empty_tag_tease_message()}
            </div>
          </div>
        </div>
        <div
          :if={@show_inline_skip?}
          class="mt-auto flex shrink-0 justify-end bg-base-200 px-2 py-1.5 dark:bg-base-300/55"
        >
          <.inline_skip_button parent_trait_id={@parent_trait_id} />
        </div>
      </div>
    </div>
    """
  end

  @doc """
  One parent trait as a tag: the trait name on top, its values inside joined
  with " · ". The parent trait is the tag unit, matching how tag counts are
  shown in the app. Shape and punched hole come from `.trait-tag` in app.css.
  """
  attr :parent_trait_id, :integer, required: true
  attr :parent_trait_name, :string, required: true
  attr :tags_traits, :list, default: []
  attr :editable, :boolean, default: true
  attr :skip_trait_id, :any, default: nil
  attr :match_note, :string, default: nil
  attr :quality, :map, default: nil
  attr :nudge, :string, default: nil
  attr :sensitivity_score, :integer, default: 0

  def trait_tag(assigns) do
    assigns =
      assigns
      |> assign(
        :tap_to_edit?,
        assigns.editable && !protected_trait_name?(assigns.parent_trait_name)
      )
      |> assign(
        :show_inline_skip?,
        is_integer(assigns.skip_trait_id) && assigns.tags_traits == [] && assigns.editable &&
          !protected_trait_name?(assigns.parent_trait_name)
      )

    ~H"""
    <div class="trait-tag-stack">
      <div class="trait-tag-wrap">
        <.trait_signal :if={@tags_traits != []} quality={@quality} />
        <%!-- Blank tags pulse like the List view's empty prompt, staggered per trait --%>
        <div
          id={"trait-card-#{@parent_trait_id}"}
          class={[
            "trait-card-animate trait-tag",
            @tags_traits == [] && "trait-tag--empty empty-trait-header-strobe",
            @tap_to_edit? && "trait-tag--editable"
          ]}
          style={@tags_traits == [] && "--animation-delay: #{rem(abs(@parent_trait_id), 2000)}ms"}
          phx-click={@tap_to_edit? && "edit_tags"}
          phx-value-id={@tap_to_edit? && @parent_trait_id}
        >
          <span class="flex flex-wrap items-center gap-x-2 gap-y-1">
            <span class="trait-tag__name">
              {@parent_trait_name}
              <.icon :if={@tap_to_edit?} name="hero-chevron-right" class="h-4 w-4 shrink-0" />
            </span>
            <SensitivityComponents.sensitivity_label
              :if={is_integer(@sensitivity_score)}
              score={@sensitivity_score}
            />
          </span>
          <span :if={@tags_traits != []} class="trait-tag__values">
            {Enum.map_join(@tags_traits, " · ", fn {_tag_id, tag_value, _order} -> tag_value end)}
          </span>
          <span :if={@tags_traits == []} class="trait-tag__empty">
            {empty_tag_tease_message()}
            <.inline_skip_button
              :if={@show_inline_skip?}
              parent_trait_id={@parent_trait_id}
              class="ml-auto"
            />
          </span>
          <span :if={@match_note} class="trait-match" title={@match_note}>{@match_note}</span>
        </div>
      </div>
      <p :if={@nudge} class="trait-nudge">{@nudge}</p>
    </div>
    """
  end

  attr :quality, :map, default: nil
  attr :inline, :boolean, default: false

  def trait_signal(assigns) do
    quality = assigns.quality
    status = if is_map(quality), do: quality[:status]
    # A skip fills the hole with the tag border. Green, yellow, and red
    # replace that. No reading at all leaves the hole empty.
    neutral? = status == :skipped
    status = if status in [:green, :yellow, :red], do: status

    assigns =
      assigns
      |> assign(:status, status)
      |> assign(:neutral?, neutral?)
      |> assign(:label, status && signal_label(quality))

    ~H"""
    <span
      :if={@label}
      class={[
        "trait-signal",
        @inline && "trait-signal--inline",
        "trait-signal--#{@status}"
      ]}
      title={@label}
      aria-label={@label}
    >
    </span>
    <span
      :if={@neutral? && !@inline}
      class="trait-signal trait-signal--neutral"
      aria-label="Skipped"
    >
    </span>
    """
  end

  defp signal_label(%{status: :green}), do: "In good shape"

  defp signal_label(%{status: status, reasons: reasons}) do
    text =
      Enum.find_value(reasons, fn reason ->
        if reason.status == status, do: reason.text
      end)

    prefix = if status == :red, do: "Needs attention", else: "Needs review"
    "#{prefix}: #{text}"
  end

  def protected_trait_name?(name), do: name in @protected_traits

  @doc """
  Returns the next tag tease prompt from `TagTeaseAgent` (non-repeating pool).
  """
  def empty_tag_tease_message do
    Qlarius.YouData.TagTeaseAgent.next_message()
  end
end
