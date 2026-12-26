defmodule QlariusWeb.ThreeTapStackComponent do
  @moduledoc """
  LiveComponent for displaying a stack of 3-tap ad offers.

  Accepts `force_light` assign and passes through to child offer components.
  See docs/embedded_theming.md for force_light/pub_theme strategy.
  """
  use Phoenix.LiveComponent

  import QlariusWeb.OfferHTML

  alias Qlarius.Sponster.Ads.{PublisherCredit, ThreeTap}
  alias Qlarius.Sponster.Offers
  alias QlariusWeb.WalletBalanceSync
  # Commented out unused alias - Component not directly referenced
  # alias Phoenix.Component
  # Commented out unused import - only used in commented update_ads_count function
  # import Ecto.Query, except: [update: 2, update: 3]

  @impl true
  # `layout`: "stack" (default; widgets and the public page) is one centred
  # column. "grid" (/ads) flows the same fixed-size cards into as many
  # columns as fit, which is one column on a phone.
  def render(assigns) do
    assigns = assign(assigns, :grid?, Map.get(assigns, :layout) == "grid")

    ~H"""
    <div class={if @grid?, do: "three-tap-grid", else: "w-fit mx-auto"}>
      <%= if Enum.any?(@active_offers) do %>
        <div class={if @grid?, do: "contents", else: "space-y-4"}>
          <.clickable_offer
            :for={{offer, phase} <- @active_offers}
            offer={offer}
            phase={phase}
            target={@myself}
            current_scope={@current_scope}
            recipient={Map.get(assigns, :recipient)}
            tip_only={Map.get(assigns, :tip_only, false)}
            force_light={Map.get(assigns, :force_light, false)}
            collect_error?={Map.get(@collect_errors, offer.id, false)}
          />
        </div>
      <% else %>
        <.offer_skeleton :for={_ <- 1..6} />
      <% end %>
    </div>
    """
  end

  @impl true
  def update(%{active_offers: new_offers} = assigns, socket) do
    refresh_gen = Map.get(assigns, :offers_refresh_gen, 0)
    prev_refresh_gen = Map.get(socket.assigns, :offers_refresh_gen, 0)
    force_reset? = refresh_gen != prev_refresh_gen

    old_offers = Map.get(socket.assigns, :active_offers, [])
    old_ids = Enum.map(old_offers, fn {offer, _phase} -> offer.id end)
    new_ids = Enum.map(new_offers, fn {offer, _phase} -> offer.id end)

    active_offers =
      cond do
        force_reset? ->
          # Explicit Refresh: always restart at the banner (never mid-funnel).
          Enum.map(new_offers, fn {offer, _} -> {offer, 0} end)

        old_ids == new_ids ->
          # Keep in-session phase progress across unrelated parent re-renders.
          phases = Map.new(old_offers, fn {offer, phase} -> {offer.id, phase} end)

          Enum.map(new_offers, fn {offer, _} ->
            {offer, Map.get(phases, offer.id, 0)}
          end)

        true ->
          Enum.map(new_offers, fn {offer, _} -> {offer, 0} end)
      end

    collect_errors =
      if force_reset? or old_ids != new_ids do
        %{}
      else
        Map.get(socket.assigns, :collect_errors, %{})
      end

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:active_offers, active_offers)
     |> assign(:collect_errors, collect_errors)}
  end

  # params map not fully used - only extracting offer-id for now
  @impl true
  def handle_event("click-offer", %{"offer-id" => offer_id} = _params, socket) do
    offer_id = String.to_integer(offer_id)

    with {offer, phase} <-
           Enum.find(socket.assigns.active_offers, fn {o, _p} -> o.id == offer_id end),
         true <- Offers.still_available?(offer) do
      advance_offer(socket, offer, phase)
    else
      _ ->
        {:noreply,
         update(socket, :active_offers, &Enum.reject(&1, fn {o, _} -> o.id == offer_id end))}
    end
  end

  defp advance_offer(socket, offer, phase) do
    # Native tip-only pages keep the creator for InstaTip but pass no host
    # into the ad event, so Sponster's fixed credit is not paid.
    tip_only? = Map.get(socket.assigns, :tip_only, false)

    recipient =
      PublisherCredit.host(Map.get(socket.assigns, :recipient), tip_only?: tip_only?)

    split_amount =
      if tip_only?,
        do: 0,
        else:
          (socket.assigns.current_scope.user.me_file &&
             socket.assigns.current_scope.user.me_file.split_amount) || 0

    handle_phase(socket, offer, phase, recipient, split_amount)
  end

  defp handle_phase(socket, offer, 0, _recipient, _split_amount) do
    increment_phase(socket, offer.id)
  end

  defp handle_phase(socket, offer, 1, recipient, split_amount) do
    result =
      ThreeTap.create_banner_ad_event(
        offer,
        recipient,
        split_amount,
        socket.assigns.user_ip,
        socket.assigns.host_uri.host
      )

    case result do
      {:ok, _} ->
        socket =
          socket
          |> WalletBalanceSync.sync_host_after_ad_collection()
          |> clear_collect_error(offer.id)

        increment_phase(socket, offer.id)

      {:error, reason} ->
        ThreeTap.log_collect_failure(:banner, offer.id, reason)
        {:noreply, put_collect_error(socket, offer.id)}
    end
  end

  defp handle_phase(socket, offer, 2, _recipient, _split_amount) do
    # Phase 2 click only increments the phase to show "Attention Paid" UI
    # The actual payment and ad event creation happens in the jump page controller
    # when the advertiser's page successfully loads
    increment_phase(socket, offer.id)
  end

  defp handle_phase(socket, _offer, _, _recipient, _split_amount), do: {:noreply, socket}

  defp put_collect_error(socket, offer_id) do
    errors = Map.put(Map.get(socket.assigns, :collect_errors, %{}), offer_id, true)
    assign(socket, :collect_errors, errors)
  end

  defp clear_collect_error(socket, offer_id) do
    errors = Map.delete(Map.get(socket.assigns, :collect_errors, %{}), offer_id)
    assign(socket, :collect_errors, errors)
  end

  defp increment_phase(socket, offer_id) do
    new_offers =
      Enum.map(socket.assigns.active_offers, fn {offer, phase} ->
        if offer.id == offer_id, do: {offer, phase + 1}, else: {offer, phase}
      end)

    {:noreply, assign(socket, :active_offers, new_offers)}
  end

  # Commented out unused function - not called anywhere in the codebase
  # defp update_ads_count(socket) do
  #   ads_count =
  #     from(o in Offer,
  #       where:
  #         o.me_file_id == ^socket.assigns.current_scope.user.me_file.id and o.is_current == true
  #     )
  #     |> Repo.aggregate(:count)

  #   current_scope = Map.put(socket.assigns.current_scope, :ads_count, ads_count)
  #   assign(socket, :current_scope, current_scope)
  # end
end
