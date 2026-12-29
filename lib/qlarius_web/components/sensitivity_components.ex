defmodule QlariusWeb.SensitivityComponents do
  use Phoenix.Component
  import QlariusWeb.CoreComponents, only: [popover: 1]
  alias Phoenix.LiveView.JS
  alias Qlarius.Accounts.Acknowledgements

  @very_personal_note %{
    title: "Want to include very personal tags?",
    body: [
      "Some tags cover things like health, faith, politics and orientation, and this is one of them.",
      "If you say yes, Builder will suggest one now and then, always marked. Skip any you like, and change your mind anytime.",
      "Your MeFile pulls relevance in. It never flows out to advertisers. We never sell or share your MeFile. Ever."
    ],
    footer: "Declared, not shared."
  }

  defp label(0), do: "Everyday"
  defp label(1), do: "Personal"
  defp label(2), do: "Very personal"

  defp dot_color(0), do: "bg-green-500"
  defp dot_color(1), do: "bg-yellow-400"
  defp dot_color(2), do: "bg-orange-300"

  attr :score, :integer, required: true
  attr :id, :string, required: true
  attr :very_personal, :atom, default: nil

  @doc "The level and its guide in the tag editor. Everyday tags show nothing."
  def sensitivity_editor(assigns) do
    assigns = assign(assigns, :notice, Acknowledgements.notice())

    ~H"""
    <div
      :if={@score > 0}
      data-sensitivity-score={@score}
      class="text-left text-sm text-base-content"
    >
      <div class="flex items-center">
        <.sensitivity_level score={@score} />
        <.popover
          id={@id}
          placement="bottom"
          position_strategy="fixed"
          trigger_type="click"
          shift_padding={12}
          class="z-[10000]! w-[min(22rem,calc(100vw-1.5rem))] text-left text-base-content shadow-xl"
        >
          <:trigger>
            <button
              type="button"
              aria-label="About tag sensitivity"
              aria-controls={"#{@id}-content"}
              aria-haspopup="dialog"
              class="-my-1 flex size-10 cursor-pointer items-center justify-center rounded-full text-base-content/70 hover:text-base-content focus-visible:outline-2 focus-visible:outline-primary"
            >
              <span
                aria-hidden="true"
                class="grid size-5 place-items-center rounded-full border border-current text-xs font-semibold"
              >
                ?
              </span>
            </button>
          </:trigger>
          <:content>
            <div class="max-h-[inherit] space-y-2 overflow-y-auto overscroll-contain p-4">
              <p class="text-sm font-medium leading-snug">
                Dots show how personal a tag may feel.
              </p>
              <.sensitivity_guide id={@id} notice={@notice} />
            </div>
          </:content>
        </.popover>
      </div>
      <p :if={@score == 2} class="text-sm leading-snug text-base-content/80">
        Add it only if it's worth it to you. You can remove it anytime.
      </p>
      <button
        :if={@score == 2 && @very_personal == :included}
        id="very-personal-off"
        type="button"
        class="link text-sm text-base-content/70"
        phx-click="guided_very_personal_off"
      >
        Stop suggesting very personal tags
      </button>
      <p
        :if={@score == 2 && @very_personal == :left_out}
        id="very-personal-left-out"
        role="status"
        class="text-sm leading-snug text-base-content/70"
      >
        Builder won't suggest these for now. Your saved tags haven't changed.
      </p>
    </div>
    """
  end

  attr :score, :integer, required: true

  @doc "The dots and the name of a level, as the tag editor shows them."
  def sensitivity_level(assigns) do
    ~H"""
    <span class="inline-flex items-center">
      <span aria-hidden="true" class="mr-1.5 inline-flex gap-1">
        <span
          :for={n <- 0..2}
          class={[
            "size-2 rounded-full",
            if(n <= @score, do: dot_color(@score), else: "bg-base-content/15")
          ]}
        />
      </span>
      <span class="font-medium">{label(@score)}</span>
    </span>
    """
  end

  defp sensitivity_guide(assigns) do
    ~H"""
    <div class="space-y-2 text-sm leading-snug">
      <h3 id={"#{@id}-title"} tabindex="-1" class="text-base font-semibold outline-none">
        {@notice.title}
      </h3>
      <div id={"#{@id}-body"} class="space-y-2">
        <p :for={paragraph <- @notice.body}>{paragraph}</p>
      </div>
      <p class="font-medium text-base-content/70">{@notice.footer}</p>
      <div class="flex flex-wrap items-center justify-between gap-2 border-t border-base-content/10 pt-3">
        <img src="/images/YouData_logo_color_horiz.svg" alt="YouData" class="h-6 w-auto" />
        <span class="font-semibold text-youdata-700 dark:text-youdata-300">#meismine</span>
      </div>
    </div>
    """
  end

  attr :target, :any, default: nil
  attr :id, :string, default: "sensitivity-notice"
  attr :show_branding, :boolean, default: false
  attr :decline, :string, default: nil, doc: "Event for Not now, where declining is possible"

  def sensitivity_notice(assigns) do
    assigns = assign(assigns, :notice, Acknowledgements.notice())

    ~H"""
    <section
      id={@id}
      aria-labelledby={"#{@id}-title"}
      aria-describedby={"#{@id}-body"}
      data-version={@notice.version}
      phx-mounted={JS.push_focus() |> JS.focus(to: "##{@id}-title")}
      phx-remove={JS.pop_focus()}
      class="mx-auto w-full max-w-md text-left text-base-content"
    >
      <%= if @show_branding do %>
        <.sensitivity_guide id={@id} notice={@notice} />
      <% else %>
        <h2 id={"#{@id}-title"} tabindex="-1" class="text-xl font-semibold leading-tight outline-none">
          {@notice.title}
        </h2>
        <div id={"#{@id}-body"} class="mt-4 space-y-3 text-base leading-snug">
          <p :for={paragraph <- @notice.body}>{paragraph}</p>
        </div>
      <% end %>
      <button
        id={"#{@id}-start"}
        type="button"
        phx-click="start_tagging"
        phx-target={@target}
        phx-disable-with={@notice.button}
        class="btn btn-primary mt-4 min-h-12 w-full rounded-full"
      >
        {@notice.button}
      </button>
      <button
        :if={@decline}
        id={"#{@id}-later"}
        type="button"
        phx-click={@decline}
        phx-target={@target}
        class="btn btn-ghost mt-2 min-h-12 w-full rounded-full"
      >
        Not now
      </button>
      <p :if={!@show_branding} class="mt-3 text-center text-xs font-medium text-base-content/65">
        {@notice.footer}
      </p>
    </section>
    """
  end

  @doc "Asks once, on the first Very personal card opened in Builder."
  def very_personal_prompt(assigns) do
    assigns = assign(assigns, :note, @very_personal_note)

    ~H"""
    <section
      id="very-personal-prompt"
      aria-labelledby="very-personal-prompt-title"
      aria-describedby="very-personal-prompt-body"
      phx-mounted={JS.push_focus() |> JS.focus(to: "#very-personal-prompt-title")}
      phx-remove={JS.pop_focus()}
      class="mx-auto w-full max-w-md text-left text-base-content"
    >
      <.sensitivity_guide id="very-personal-prompt" notice={@note} />
      <button
        id="very-personal-yes"
        type="button"
        phx-click="guided_very_personal_yes"
        class="btn btn-primary mt-4 min-h-12 w-full rounded-full"
      >
        Yes, include them
      </button>
      <button
        id="very-personal-later"
        type="button"
        phx-click="guided_very_personal_later"
        class="btn btn-ghost mt-2 min-h-12 w-full rounded-full"
      >
        Not now
      </button>
    </section>
    """
  end
end
