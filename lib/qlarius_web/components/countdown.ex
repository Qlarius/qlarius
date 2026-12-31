defmodule QlariusWeb.Components.TiqitExpirationCountdown do
  @moduledoc """
  Time left on a tiqit, as a badge (`badge/1`) or inside a sentence (`text/1`).

  Both read like "2h 59m left". The server renders the first value and the
  `TiqitExpirationCountdown` hook keeps it current, so `format_remaining/1` here
  and `formatRemaining` in app.js must give the same text.
  """
  use QlariusWeb, :html

  # The last stretch turns amber, in the hook too.
  @ending_seconds 30 * 60

  attr :expires_at, :any, required: true, doc: "nil means lifetime access"
  attr :id, :string, default: nil
  attr :size, :atom, default: :md, values: [:sm, :md]
  attr :class, :any, default: nil

  def badge(%{expires_at: nil} = assigns) do
    ~H"""
    <span id={@id} class={["tiqit-countdown", "tiqit-countdown--#{@size}", @class]}>
      <.icon name="hero-check-circle" class={icon_class(@size)} /> Lifetime access
    </span>
    """
  end

  def badge(assigns) do
    assigns = assigns |> assign(:suffix, " left") |> assign_countdown("Expired")

    ~H"""
    <span
      id={@id}
      class={["tiqit-countdown", "tiqit-countdown--#{@size}", @ending? && "is-ending", @class]}
      phx-hook="TiqitExpirationCountdown"
      data-expires-at={@expires_str}
      data-countdown-suffix={@suffix}
      data-countdown-expired={@expired}
      data-countdown-root
    >
      <.icon name="hero-clock" class={icon_class(@size)} />
      <span data-countdown-display>{@display}</span>
    </span>
    """
  end

  attr :expires_at, :any, required: true
  attr :id, :string, default: nil
  attr :class, :any, default: "font-medium"
  attr :prefix, :string, default: nil, doc: "words before the time, dropped once it runs out"
  attr :suffix, :string, default: nil, doc: "words after the time, dropped once it runs out"
  attr :expired, :string, default: "expired", doc: "shown once the time runs out"

  def text(assigns) do
    assigns = assign_countdown(assigns, assigns.expired)

    ~H"""
    <span
      id={@id}
      class={["tiqit-countdown-text", @ending? && "is-ending", @class]}
      phx-hook="TiqitExpirationCountdown"
      data-expires-at={@expires_str}
      data-countdown-prefix={@prefix}
      data-countdown-suffix={@suffix}
      data-countdown-expired={@expired}
      data-countdown-root
    ><span data-countdown-display>{@display}</span></span>
    """
  end

  @doc ~S"""
  The two largest units: "2d 4h", "2h 59m", "24m". Seconds only show in the last
  ten minutes ("9m 12s"), so the text isn't restless before then.
  """
  def format_remaining(seconds) when is_integer(seconds) do
    {days, rest} = {div(seconds, 86_400), rem(seconds, 86_400)}
    {hours, rest} = {div(rest, 3_600), rem(rest, 3_600)}
    {minutes, secs} = {div(rest, 60), rem(rest, 60)}

    cond do
      days > 0 -> join_units([{days, "d"}, {hours, "h"}])
      hours > 0 -> join_units([{hours, "h"}, {minutes, "m"}])
      minutes >= 10 -> "#{minutes}m"
      true -> join_units([{minutes, "m"}, {secs, "s"}])
    end
  end

  defp join_units(units) do
    case Enum.reject(units, fn {amount, _unit} -> amount == 0 end) do
      [] -> "0s"
      units -> Enum.map_join(units, " ", fn {amount, unit} -> "#{amount}#{unit}" end)
    end
  end

  defp assign_countdown(assigns, expired) do
    expires_at = to_utc(assigns.expires_at)
    seconds = DateTime.diff(expires_at, DateTime.utc_now())

    display =
      if seconds > 0,
        do: "#{assigns[:prefix]}#{format_remaining(seconds)}#{assigns[:suffix]}",
        else: expired

    assigns
    |> assign(:id, assigns.id || "countdown-#{System.unique_integer([:positive])}")
    |> assign(:expires_str, DateTime.to_iso8601(expires_at))
    |> assign(:expired, expired)
    |> assign(:display, display)
    |> assign(:ending?, seconds > 0 and seconds < @ending_seconds)
  end

  # Utilities, because the icon's own default size outranks component classes.
  defp icon_class(:sm), do: "size-3.5 shrink-0 opacity-70"
  defp icon_class(:md), do: "size-4 shrink-0 opacity-70"

  defp to_utc(%DateTime{} = datetime), do: datetime
  defp to_utc(%NaiveDateTime{} = datetime), do: DateTime.from_naive!(datetime, "Etc/UTC")
end
