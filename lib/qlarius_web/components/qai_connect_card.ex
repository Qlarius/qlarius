defmodule QlariusWeb.Components.QaiConnectCard do
  use Phoenix.Component

  import QlariusWeb.CoreComponents, only: [icon: 1]

  alias Qlarius.Qai.Messaging

  attr :id, :string, default: "qai-connect-card"
  attr :connected, :boolean, default: false
  attr :signed_in, :boolean, default: true
  attr :auth_href, :string, default: nil
  attr :compact, :boolean, default: false
  attr :welcome, :boolean, default: false
  attr :continue_href, :string, default: nil
  attr :continue_label, :string, default: "Continue to Qadabra"
  attr :on_continue, :any, default: nil
  attr :skip_href, :string, default: nil
  attr :skip_label, :string, default: "Skip for now"
  attr :on_skip, :any, default: nil

  def qai_connect_card(assigns) do
    phone = Messaging.phone_number()
    formatted_phone = Messaging.formatted_phone_number(phone)
    apple_uri = Messaging.sms_uri(:apple)
    android_uri = Messaging.sms_uri(:android)
    qr_svg = Messaging.qr_svg(width: if(assigns.compact, do: 168, else: 200))

    assigns =
      assigns
      |> assign(:phone, phone)
      |> assign(:formatted_phone, formatted_phone)
      |> assign(:apple_uri, apple_uri)
      |> assign(:android_uri, android_uri)
      |> assign(:qr_svg, qr_svg)

    ~H"""
    <div id={@id} class="w-full space-y-5 text-center">
      <div class="flex flex-col items-center gap-3">
        <div class="h-16 w-16 overflow-hidden rounded-2xl shadow-md ring-1 ring-base-content/10">
          <img
            src="/images/qai_avatar.png"
            alt="Qai"
            class="h-full w-full object-cover"
          />
        </div>

        <%= if @connected do %>
          <div class="inline-flex items-center gap-1.5 rounded-md bg-success/15 px-2.5 py-1 text-xs font-semibold text-success">
            <.icon name="hero-check-circle" class="h-4 w-4" /> Connected in Messages
          </div>
          <h2 class="text-2xl font-bold tracking-tight text-base-content">
            We're connected
          </h2>
          <p class="max-w-sm text-sm leading-relaxed text-base-content/75">
            Check your Messages app for my welcome reply and contact card so you can save me to your contacts.
          </p>
        <% else %>
          <h2 class="text-2xl font-bold tracking-tight text-base-content">
            Message Qai
          </h2>
          <p class="max-w-sm text-sm leading-relaxed text-base-content/75">
            I'm Qai, your Qadabra AI concierge. Message me directly and I'll alert you when Sponster ads are ready, help build your MeFile, and keep you posted on what matters — and I promise to stay well-behaved.
          </p>
        <% end %>
      </div>

      <%= if @connected do %>
        <div class="space-y-3 pt-1">
          <%= if @on_continue do %>
            <button
              type="button"
              phx-click={@on_continue}
              class="btn btn-primary w-full rounded-full"
            >
              {@continue_label}
            </button>
          <% else %>
            <.link
              :if={@continue_href}
              navigate={@continue_href}
              class="btn btn-primary w-full rounded-full"
            >
              {@continue_label}
            </.link>
          <% end %>
        </div>
      <% else %>
        <div
          :if={not @signed_in and @auth_href}
          id={"#{@id}-auth-prompt"}
          class="rounded-2xl border border-primary/25 bg-primary/5 p-4 space-y-3 text-left"
        >
          <div class="space-y-1">
            <p class="text-sm font-semibold text-base-content">
              New to Qadabra, or not signed in?
            </p>
            <p class="text-xs leading-relaxed text-base-content/75">
              Sign in or create a free Qadabra account so Qai can connect to your MeFile and alert you when Sponster ads are ready.
            </p>
          </div>

          <.link
            navigate={@auth_href}
            class="btn btn-primary w-full rounded-full text-sm font-semibold"
          >
            Sign in or create an account
          </.link>

          <p class="text-[11px] leading-relaxed text-base-content/60 text-center">
            Already have a Qadabra account? You can text Qai from your registered phone below.
          </p>
        </div>

        <%= if is_nil(@phone) do %>
          <div class="rounded-2xl bg-base-200/70 p-4 text-sm text-base-content/75">
            Qai Messages isn't enabled in this environment yet. You can still chat with Qai anytime inside the app.
          </div>
        <% else %>
          <div class="space-y-1">
            <p class="text-xs font-medium uppercase tracking-wide text-base-content/55">
              My number
            </p>
            <p class="text-lg font-bold text-base-content">
              {@formatted_phone}
            </p>
          </div>

          <div class="space-y-2.5">
            <a
              id={"#{@id}-open-messages"}
              href={@apple_uri}
              data-apple-uri={@apple_uri}
              data-android-uri={@android_uri}
              phx-hook="QaiMessagesLink"
              class="btn btn-neutral w-full rounded-full text-base font-semibold"
            >
              <.icon name="hero-chat-bubble-left-ellipsis" class="h-5 w-5" /> Open Messages
            </a>

            <button
              id={"#{@id}-copy-number"}
              type="button"
              data-phone={@formatted_phone}
              phx-hook="QaiCopyNumber"
              class="btn btn-outline w-full rounded-full text-sm font-semibold"
            >
              <.icon name="hero-clipboard-document" class="h-4 w-4" />
              <span data-copy-label>Copy number</span>
            </button>
          </div>

          <p class="text-xs text-base-content/55">
            Tapping Open Messages pre-fills
            <span class="font-semibold text-base-content/80">"Yo Qai"</span>
            — just hit send.
          </p>

          <div class="border-t border-base-content/10 pt-5 space-y-3">
            <p class="text-xs font-medium text-base-content/60">
              Scan with your phone
            </p>
            <div class="inline-flex items-center justify-center rounded-2xl bg-white p-3 shadow-sm ring-1 ring-black/10">
              <div class={if(@compact, do: "h-[168px] w-[168px]", else: "h-[200px] w-[200px]")}>
                {Phoenix.HTML.raw(@qr_svg)}
              </div>
            </div>
          </div>

          <p class="text-[11px] leading-relaxed text-base-content/55">
            Connecting gives me permission to personalize messages from your MeFile. Pause or revoke anytime by texting STOP or in Settings.
          </p>
        <% end %>

        <div :if={@on_skip || @skip_href} class="pt-1">
          <%= if @on_skip do %>
            <button
              type="button"
              phx-click={@on_skip}
              class="btn btn-ghost btn-sm rounded-full text-base-content/70"
            >
              {@skip_label}
            </button>
          <% else %>
            <.link
              navigate={@skip_href}
              class="btn btn-ghost btn-sm rounded-full text-base-content/70"
            >
              {@skip_label}
            </.link>
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end
end
