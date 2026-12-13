defmodule QlariusWeb.SensitivityComponents do
  use Phoenix.Component
  alias Phoenix.LiveView.JS
  alias Qlarius.Accounts.Acknowledgements

  attr :score, :integer, required: true

  def sensitivity_label(assigns) do
    ~H"""
    <span
      data-sensitivity-score={@score}
      class={[
        "inline-flex shrink-0 items-center gap-1.5 whitespace-nowrap rounded-full px-2 py-1 text-xs leading-tight",
        @score == 0 && "bg-base-content/5 text-base-content/70",
        @score == 1 && "bg-primary/10 font-medium text-primary",
        @score == 2 &&
          "bg-secondary/15 font-semibold text-base-content ring-1 ring-inset ring-secondary/40"
      ]}
    >
      <span aria-hidden="true" class="inline-flex gap-0.5">
        <span
          :for={n <- 0..2}
          class={["size-1 rounded-full bg-current", n > @score && "opacity-20"]}
        />
      </span>
      {label(@score)}
    </span>
    """
  end

  defp label(0), do: "Everyday"
  defp label(1), do: "Personal"
  defp label(2), do: "Very personal"

  attr :score, :integer, required: true

  def sensitivity_editor(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-x-2 gap-y-1 text-left">
      <.sensitivity_label score={@score} />
      <p :if={@score == 2} class="text-sm leading-snug text-base-content/80">
        Very personal. Add it only if it's worth it to you. You can remove it anytime.
      </p>
    </div>
    """
  end

  attr :target, :any, default: nil
  attr :id, :string, default: "sensitivity-notice"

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
      <h2 id={"#{@id}-title"} tabindex="-1" class="text-xl font-semibold leading-tight outline-none">
        {@notice.title}
      </h2>
      <div id={"#{@id}-body"} class="my-4 space-y-3 text-base leading-snug">
        <p :for={paragraph <- @notice.body}>{paragraph}</p>
      </div>
      <button
        id={"#{@id}-start"}
        type="button"
        phx-click="start_tagging"
        phx-target={@target}
        phx-disable-with={@notice.button}
        class="btn btn-primary min-h-12 w-full rounded-full"
      >
        {@notice.button}
      </button>
      <p class="mt-3 text-center text-xs font-medium text-base-content/65">{@notice.footer}</p>
    </section>
    """
  end
end
