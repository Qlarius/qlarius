defmodule QlariusWeb.Admin.RegistrationWalkthroughLive do
  use QlariusWeb, :live_view

  import QlariusWeb.Components.MarketerUI

  alias Qlarius.Accounts.SignupIntent
  alias Qlarius.Qai.Messaging
  alias QlariusWeb.Components.{AdminSidebar, AdminTopbar}

  @dev_routes Application.compile_env(:qlarius, :dev_routes, false)
  @brands [
    {"YouData", "MeFile"},
    {"Sponster", "Matched ads, then Essentials or Home if none are ready"},
    {"Tiqit", "Browse titles in Arqade"},
    {"Qlink", "How to support a creator, with no recipient preselected"},
    {"Qai", "Message Qai, without sending a text"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    cohort = Application.get_env(:qlarius, :task_first_cohort, :off)
    sheets = Application.get_env(:qlarius, :auth_sheet, [])

    {:ok,
     assign(socket,
       page_title: "Registration walkthrough",
       dev: @dev_routes,
       brands: @brands,
       routing: rollout(SignupIntent.routing_enabled?(), cohort),
       followup: rollout(SignupIntent.followup_enabled?(), cohort),
       cohort: cohort,
       sheets: [
         {"Qlink", sheets[:on_qlink_page]},
         {"Qlinkin.bio", sheets[:on_qlinkin_bio]},
         {"Widgets", sheets[:on_widget_standalone]}
       ]
     )}
  end

  defp rollout(true, :off), do: "On"

  defp rollout(true, :internal),
    do: if(SignupIntent.routing_enabled?(), do: "Cohort only", else: "Off")

  defp rollout(_, _), do: "Off"

  @impl true
  def handle_params(_params, url, socket) do
    uri = URI.parse(url)
    origin = URI.to_string(%URI{scheme: uri.scheme, host: uri.host, port: uri.port})
    {:noreply, assign(socket, :origin, origin)}
  end

  @impl true
  def handle_event("copy_success", _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.admin {assigns}>
      <div class="flex h-screen">
        <AdminSidebar.sidebar current_user={@current_scope.user} current_path={@current_path} />
        <div class="flex min-w-0 grow flex-col">
          <AdminTopbar.topbar current_user={@current_scope.user} />
          <main id="registration-walkthrough" class="overflow-auto">
            <.page class="max-w-6xl">
              <.page_header
                title={@page_title}
                subtitle="Start where a visitor would. Watch the logo, where sign-in opens and where you land."
              >
                <:badges>
                  <span class={["badge", if(@dev, do: "badge-info", else: "badge-warning")]}>
                    {if @dev, do: "Development", else: "Production"}
                  </span>
                </:badges>
              </.page_header>

              <.instructions dev={@dev} />
              <div class="mt-4 flex flex-wrap gap-x-5 gap-y-1 text-sm" id="walkthrough-flags">
                <span>Task-first routing: <strong>{@routing}</strong></span>
                <span>Setup follow-up: <strong>{@followup}</strong></span>
                <span>Cohort: <strong>{@cohort}</strong></span>
              </div>
              <p :if={@cohort == :internal} class="mt-1 text-sm">
                Holdouts keep the chooser and standard Home prompts. Routing and follow-up
                can differ between attempts and accounts.
              </p>

              <nav aria-label="Walkthrough sections" class="my-6 flex flex-wrap gap-2">
                <a
                  :for={
                    {id, label} <- [
                      {"connect", "Connect"},
                      {"brands", "Brands"},
                      {"widgets", "Creators & widgets"},
                      {"tiqit", "Tiqit"},
                      {"follow-up", "Qai & Home"}
                    ]
                  }
                  href={"##{id}"}
                  class="btn btn-sm rounded-full"
                >
                  {label}
                </a>
              </nav>

              <div class="space-y-6">
                <.panel id="connect" title="Connect" flush>
                  <.scenario
                    title="First visit"
                    needs="Start with a new number. Complete the code, alias, sex, birthdate, valid standard home ZIP and both confirmations."
                    path={~p"/connect"}
                    origin={@origin}
                    id="first-visit"
                  >
                    Qadabra starts with the phone step.
                    <%= if @routing == "Off" do %>
                      After signup, the welcome chooser offers Qai, Essentials, Ads or Home.
                    <% else %>
                      Task-first skips the chooser after signup: matched ads if ready,
                      otherwise unfinished Essentials, then Home if neither is available.
                    <% end %>
                  </.scenario>
                  <.scenario
                    title="Returning visitor"
                    needs="Sign out in the visitor window and use the same number."
                    path={~p"/connect"}
                    origin={@origin}
                    id="returning"
                  >
                    Code only for a complete account. No signup or welcome. Expect Home
                    unless a task is waiting; a brand alone does not change that.
                  </.scenario>
                  <.scenario
                    title="Friend referral"
                    needs="Get a test referrer’s code from /referrals. In the private window, replace CODE in /connect?ref=CODE."
                  >
                    No code to retype. A valid referral credits the referrer once for a new
                    account; it doesn’t choose the destination. Compare with First visit.
                  </.scenario>
                  <.scenario
                    title="Protected wallet"
                    needs="Start signed out. Try a returning account with a complete profile."
                    id="wallet"
                    path={~p"/wallet"}
                    origin={@origin}
                  >
                    Connect first, then Wallet after access checks. An incomplete profile
                    stays at Connect; a missing ZIP alone doesn’t block a returning user.
                  </.scenario>
                  <.scenario
                    title="Task before brand"
                    needs="Open a Tiqit campaign with an explicit return to Qai."
                    id="task-before-brand"
                    path={~p"/connect?utm_brand=tiqit&return_to=/text/qai"}
                    origin={@origin}
                  >
                    <%= if @routing == "Off" do %>
                      New accounts still get the chooser. Try a returning account to follow the Qai link.
                    <% else %>
                      Task-first returns to Message Qai, not Tiqit. No message is sent.
                    <% end %>
                  </.scenario>
                </.panel>

                <.panel
                  id="brands"
                  title="Brand-only links"
                  description="Start fresh for each link. The phone step stays Qadabra; the campaign does not change the logo."
                  flush
                >
                  <.scenario
                    :for={{brand, destination} <- @brands}
                    id={"brand-#{String.downcase(brand)}"}
                    title={brand}
                    path={~p"/connect?#{[utm_brand: String.downcase(brand)]}"}
                    origin={@origin}
                  >
                    <strong :if={@routing == "Off"}>Chooser.</strong>
                    {if @routing == "On", do: "After signup:", else: "With task-first:"} {destination}.
                  </.scenario>
                </.panel>

                <.panel id="widgets" title="Creators & widgets" flush>
                  <div class="space-y-1 border-b border-base-300 px-6 py-4 text-sm">
                    <p class="flex flex-wrap gap-x-4 gap-y-1">
                      <strong>In-place sign-in</strong>
                      <span :for={{label, enabled} <- @sheets}>
                        {label}: {if enabled, do: "On", else: "Off"}
                      </span>
                    </p>
                    <p>
                      In a new account’s embedded welcome, Continue keeps you on the page;
                      Qai is optional. A widget in an iframe may open a popup.
                      When in-place sign-in is off, follow the link to Connect.
                    </p>
                  </div>
                  <.scenario
                    title="Qlink tip"
                    needs="Open a test creator’s /@ALIAS link. Try adding ?utm_brand=tiqit&ref=CODE with a valid test referral. Choose Tip and an amount."
                  >
                    Check the creator, amount and eligible balance on return. Purchase credit
                    can’t fund a tip. A shortfall may offer ads. Stop at Confirm tip.
                  </.scenario>
                  <.scenario
                    title="Tipjar & ad drawer"
                    needs="Replace SPLIT in /widgets/ads_ext/SPLIT with a test publisher’s split code. The bare widget is empty. Open the ad drawer."
                  >
                    Return to the drawer without collecting. With no ads, look for an empty
                    state or Essentials and a way back to the publisher.
                  </.scenario>
                  <.scenario
                    title="InstaTip"
                    needs="Replace SPLIT in /widgets/insta_tip?split_code=SPLIT with a test recipient’s split code. Choose an amount while signed out."
                  >
                    Look for Sponster sign-in, then the selected amount for review. Don’t send it.
                  </.scenario>
                  <.scenario
                    title="Popup handoff"
                    needs="Allow popups on a test publisher page. Start Connect from its embedded widget, not a pasted /connect?popup=1 URL."
                  >
                    The phone step opens separately. After signup, Continue passes through
                    /auth/popup_done and the original widget reconnects. If blocked, use
                    full-page Connect and check that the draft returns.
                  </.scenario>
                </.panel>

                <.panel id="tiqit" title="Tiqit" flush>
                  <.scenario
                    title="Browse Arqade"
                    needs="No link or ID needed. Choose a published title for a deeper visit."
                    id="arqade"
                    path={~p"/tiqit/arqade"}
                    origin={@origin}
                  >
                    Browse before signing in. Open owned content directly or review the
                    selected Tiqit and price before payment.
                  </.scenario>
                  <.scenario
                    title="Widget & Pass"
                    needs="Pick a title in the widget or on Qlink. For a Pass, use /widgets/tiqit_pass/CATALOG_ID with an existing offer."
                    id="arqade-widget"
                    path={~p"/widgets/arqade"}
                    origin={@origin}
                  >
                    Look for Tiqit branding. Return to the selected offer, not a new purchase.
                    Stop before confirming.
                  </.scenario>
                  <.scenario title="Gift" needs="Use an existing test gift link: /tiqit/gift/TOKEN.">
                    Look for the sender when available and a free claim, not checkout.
                    Stop before claiming. An expired gift needs a fresh link.
                  </.scenario>
                  <.scenario
                    title="Share"
                    needs="Use an existing test share link: /tiqit/share/TOKEN."
                  >
                    The shared piece opens without payment. Check the access granted;
                    stop before any claim. An unrelated campaign shouldn’t replace the piece.
                  </.scenario>
                </.panel>

                <.panel id="follow-up" title="Qai & Home" flush>
                  <.scenario
                    title="Message Qai"
                    needs="Visit signed out. Choose Sign in or create an account."
                    id="qai"
                    path={~p"/text/qai"}
                    origin={@origin}
                  >
                    Connect points back to Qai. Web signup alone doesn’t start messaging
                    or send a welcome card. Leave the next message unsent.
                  </.scenario>
                  <.scenario
                    title="From a conversation"
                    needs="Use the web handoff without texting a phone."
                    id="go-connect"
                    path={~p"/go/connect"}
                    origin={@origin}
                  >
                    The handoff opens Connect with a return to /text/qai.
                  </.scenario>
                  <.scenario
                    title="Direct return to Qai"
                    needs="Start at Connect with the same return link."
                    id="return-qai"
                    path={~p"/connect?return_to=/text/qai"}
                    origin={@origin}
                  >
                    {if @routing == "Off",
                      do: "New accounts see the chooser first.",
                      else: "Task-first opens Qai after signup."} A returning visitor goes back to Qai after sign-in.
                  </.scenario>
                  <.scenario
                    title="After the task"
                    needs="Stay signed in as the visitor. Visit Home with an unfinished setup step."
                    id="home"
                    path={~p"/home"}
                    origin={@origin}
                  >
                    <%= if @followup == "Off" do %>
                      Expect standard Home suggestions, not the single task-first offer.
                    <% else %>
                      With follow-up, expect at most one step. Later pauses setup reminders
                      for the rest of the local day, not requested replies or opted-in ad alerts.
                    <% end %>
                  </.scenario>
                </.panel>
              </div>
            </.page>
          </main>
        </div>
      </div>
    </Layouts.admin>
    """
  end

  attr :dev, :boolean, required: true

  def instructions(assigns) do
    assigns =
      assign(assigns,
        bypass: assigns.dev and Application.get_env(:qlarius, :bypass_phone_verification) == true,
        simulator: assigns.dev and match?({:ok, _}, Messaging.adapter_for("local"))
      )

    ~H"""
    <div class="space-y-2 text-sm leading-relaxed">
      <p>
        <strong>Paste a copied link into a signed-out private window.</strong>
        A new tab shares your admin session. Reset by signing out or closing all private windows,
        not by deleting accounts.
      </p>
      <div class="rounded-xl border border-warning/50 bg-warning/10 px-4 py-3">
        <p :if={!@bypass}>
          <strong>Real effects.</strong> Verification can send a real SMS. Use only an
          approved number you control. Stop before requesting a code unless authorized.
        </p>
        <p :if={@bypass}>
          <strong>Local verification.</strong> Use a fresh 555 number and code 000000.
          No verification SMS. Avoid 555-123-4568 (reserved for proxy signup).
        </p>
        <p>
          Signups create accounts and may credit referrals. Stop before tips, ad collection,
          purchases, claims or messages.
        </p>
      </div>
      <p :if={@simulator}>
        Saved test account? Use only the <a href="/dev/qai_messages" class="link font-medium">local Qai simulator</a>.
      </p>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :needs, :string, default: nil
  attr :id, :string, default: nil
  attr :path, :string, default: nil
  attr :origin, :string, default: nil
  slot :inner_block, required: true

  defp scenario(assigns) do
    ~H"""
    <article
      id={@id}
      class="relative grid gap-3 border-b border-base-300 px-6 py-4 text-sm leading-relaxed last:border-0 hover:bg-base-200/30 md:grid-cols-[minmax(0,1fr)_minmax(0,1.1fr)_7rem] md:gap-6"
    >
      <div class="min-w-0 [overflow-wrap:anywhere]">
        <h3 class="flex items-center font-semibold max-md:mb-2 max-md:min-h-10 max-md:pe-32">
          {@title}
        </h3>
        <p :if={@needs} class="text-base-content/75">{@needs}</p>
        <a
          :if={@path}
          href={@path}
          target="_blank"
          rel="noopener noreferrer"
          class="link underline-offset-2 decoration-primary"
          title="Open in a new tab using this admin session"
        >
          {@path}<.icon name="hero-arrow-top-right-on-square" class="ms-1 size-3" />
        </a>
      </div>
      <p>
        <span class="block text-xs font-semibold text-base-content/70">Expect</span>
        {render_slot(@inner_block)}
      </p>
      <%= if @path do %>
        <div class="self-center max-md:absolute max-md:end-6 max-md:top-4">
          <input
            id={"url-#{@id}"}
            class="sr-only"
            readonly
            tabindex="-1"
            aria-label={"#{@title} URL"}
            value={@origin <> @path}
          />
          <button
            id={"copy-#{@id}"}
            type="button"
            class="btn rounded-full border-primary/30 bg-primary/10 text-base-content hover:bg-primary/20 md:btn-sm"
            aria-label={"Copy link for #{@title}"}
            phx-hook="CopyToClipboard"
            data-target={"url-#{@id}"}
          >
            <.icon name="hero-clipboard-document" class="size-4" />
            <span data-copy-label aria-live="polite">Copy link</span>
          </button>
        </div>
      <% else %>
        <span class="badge badge-sm self-center max-md:absolute max-md:end-6 max-md:top-6">
          Manual
        </span>
      <% end %>
    </article>
    """
  end
end
