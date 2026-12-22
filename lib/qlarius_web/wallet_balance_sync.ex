defmodule QlariusWeb.WalletBalanceSync do
  @moduledoc """
  PubSub subscription and assign refresh for `wallet_balance` / `wallet_strip` UI.

  LiveViews that render wallet pills should call `subscribe/1` when connected and
  delegate wallet-related `handle_info/2` messages here so every instance on the
  page receives updated assigns (announcer bar, drawer header, arqade strip, etc.).
  """

  alias Qlarius.Accounts.Scope
  alias Qlarius.Accounts.User
  alias Qlarius.Repo
  alias Qlarius.Wallets
  alias Qlarius.Wallets.LedgerHeader
  alias Qlarius.Wallets.MeFileStatsBroadcaster
  alias Qlarius.YouData.MeFiles.MeFile
  alias Qlarius.Nudges

  import Ecto.Query, only: [from: 2]

  @doc """
  Notify all subscribed LiveViews after a balance change (mobile header,
  arqade strip, sidebar, extension iframe, etc.).

  Sends `{:me_file_balance_updated, balance}` on the me_file stats topic and
  `:update_balance` on `wallet:USER_ID`.
  """
  def broadcast_balance_change(%User{} = user, balance) do
    MeFileStatsBroadcaster.broadcast_user_balance_updated(user, balance)
    :ok
  end

  def broadcast_balance_change(%User{} = user) do
    broadcast_balance_change(user, Wallets.get_user_current_balance(user))
  end

  @doc "Subscribe to me_file stats + wallet topics for the scoped user."
  def subscribe(socket) do
    socket = drop_subscriptions(socket)

    case wallet_user(socket) do
      {user_id, me_file_id} when is_integer(user_id) ->
        me_file_id =
          if is_integer(me_file_id), do: me_file_id, else: resolve_me_file_id(socket)

        topics =
          if is_integer(me_file_id) do
            MeFileStatsBroadcaster.subscribe_to_me_file_stats(me_file_id)
            ["wallet:#{user_id}", MeFileStatsBroadcaster.topic(me_file_id)]
          else
            ["wallet:#{user_id}"]
          end

        Phoenix.PubSub.subscribe(Qlarius.PubSub, "wallet:#{user_id}")
        assign(socket, :wallet_sync_topics, topics)

      _ ->
        socket
    end
  end

  @doc "Drop wallet PubSub subscriptions left by a previous scope."
  def drop_subscriptions(socket) do
    Enum.each(socket.assigns[:wallet_sync_topics] || [], fn topic ->
      Phoenix.PubSub.unsubscribe(Qlarius.PubSub, topic)
    end)

    assign(socket, :wallet_sync_topics, [])
  end

  @doc """
  After an ad collection in a LiveComponent on the parent LV, push an immediate
  wallet/stats refresh to this process (banner tap runs in the drawer LC).
  """
  def sync_host_after_ad_collection(socket) do
    case socket.assigns[:current_scope] do
      %{user: %{me_file: %{id: me_file_id}}} when is_integer(me_file_id) ->
        send(self(), {:refresh_wallet_balance, me_file_id})
        socket

      _ ->
        socket
    end
  end

  @doc false
  def sync_message?({:me_file_balance_updated, _}), do: true
  def sync_message?(:update_balance), do: true
  def sync_message?(:ledger_updated), do: true
  def sync_message?({:me_file_ledger_updated, _}), do: true
  def sync_message?({:refresh_wallet_balance, _}), do: true
  def sync_message?({:me_file_stats_updated, _}), do: true
  def sync_message?({:me_file_offers_updated, _}), do: true
  def sync_message?(_), do: false

  @doc false
  def wallet_message?(msg), do: sync_message?(msg)

  @doc """
  Applies a known balance to socket assigns. Updates `:current_scope`, and
  `:balance` / `:current_balance` when those assigns exist (arqade strip, modals).
  """
  def assign_wallet_fields(socket, new_balance) do
    case socket.assigns[:current_scope] do
      scope when not is_nil(scope) ->
        tippable = tippable_for_scope(scope)
        current_scope = Scope.put_wallet(scope, new_balance, tippable)

        socket
        |> assign(:current_scope, current_scope)
        |> maybe_assign(:current_balance, new_balance)
        |> maybe_assign(:balance, new_balance)
        |> maybe_push_extension_balance(new_balance)
        |> maybe_assign_daily_gift_available()

      _ ->
        socket
    end
  end

  @doc "Refetch balance from the database and apply to assigns."
  def refetch_and_assign(socket) do
    case socket.assigns[:current_scope] do
      %{user: user} ->
        me_file =
          case user do
            %{me_file: %MeFile{id: id}} when is_integer(id) -> Repo.get(MeFile, id)
            _ -> Repo.preload(user, :me_file).me_file
          end

        summary = Wallets.consumer_wallet_summary(me_file)

        case socket.assigns[:current_scope] do
          scope when not is_nil(scope) ->
            current_scope =
              Scope.put_wallet(scope, summary.available_to_spend, summary.available_to_tip)

            socket
            |> assign(:current_scope, current_scope)
            |> maybe_assign(:current_balance, summary.available_to_spend)
            |> maybe_assign(:balance, summary.available_to_spend)
            |> maybe_push_extension_balance(summary.available_to_spend)
            |> maybe_assign_daily_gift_available()

          _ ->
            socket
        end

      _ ->
        socket
    end
  end

  @doc """
  Refetch full me_file stats into `:current_scope` (wallet, ads_count,
  offered_amount, ad counts, etc.) from the database.
  """
  def refresh_scope_stats(socket) do
    case scope_user(socket) do
      nil ->
        socket

      user ->
        refreshed = user |> Scope.for_user() |> hold_offer_stats(socket)

        socket
        |> assign(:current_scope, refreshed)
        |> maybe_assign(:current_balance, refreshed.wallet_balance)
        |> maybe_assign(:balance, refreshed.wallet_balance)
        |> maybe_refresh_nudges(refreshed)
    end
  end

  # A page that edits tags keeps the ad count it opened with. Watching the
  # badge move after each save would show which answers bring sponsors. Ads is
  # current the moment it opens.
  @held_stats ~w(ads_count three_tap_ad_count video_ad_count offered_amount)a

  defp hold_offer_stats(refreshed, %{assigns: %{hold_offer_stats: true, current_scope: shown}}),
    do: struct(refreshed, Map.take(shown, @held_stats))

  defp hold_offer_stats(refreshed, _socket), do: refreshed

  @doc "Route a wallet/stats PubSub message to the appropriate assign refresh."
  def handle_sync_message({:me_file_balance_updated, new_balance}, socket) do
    socket
    |> assign_wallet_fields(new_balance)
    |> maybe_reload_wallet_ledger()
  end

  def handle_sync_message(:update_balance, socket) do
    socket
    |> refetch_and_assign()
    |> maybe_reload_wallet_ledger()
  end

  def handle_sync_message(:ledger_updated, socket), do: maybe_reload_wallet_ledger(socket)

  def handle_sync_message({:me_file_ledger_updated, _me_file_id}, socket),
    do: maybe_reload_wallet_ledger(socket)

  def handle_sync_message({:refresh_wallet_balance, _me_file_id}, socket) do
    socket
    |> refetch_and_assign()
    |> maybe_reload_wallet_ledger()
  end

  def handle_sync_message({:me_file_stats_updated, _me_file_id}, socket),
    do: refresh_scope_stats(socket)

  def handle_sync_message({:me_file_offers_updated, _me_file_id}, socket),
    do: refresh_scope_stats(socket)

  def handle_info_message(msg, socket), do: handle_sync_message(msg, socket)

  @doc """
  Wallet sync hook entry point: refresh assigns, then optionally notify the
  hosting parent or forward to a registered inline embed.

  Parent↔embed ping-pong is avoided by never forwarding after
  `{:me_file_balance_updated, _}` (the embed already has that balance) and
  never notifying the parent after `:update_balance` (the parent sent or will
  receive that refetch itself).
  """
  def apply_sync_hook(socket, msg) do
    msg
    |> handle_sync_message(socket)
    |> maybe_notify_parent_after_sync(msg)
    |> maybe_forward_to_inline_embed(msg)
  end

  @doc false
  def notify_parent_after_sync?({:me_file_balance_updated, _}), do: false
  def notify_parent_after_sync?(:update_balance), do: false
  def notify_parent_after_sync?(:ledger_updated), do: false
  def notify_parent_after_sync?({:me_file_ledger_updated, _}), do: false
  def notify_parent_after_sync?(_), do: true

  @doc false
  def forward_to_inline_embed?({:me_file_balance_updated, _}), do: false
  def forward_to_inline_embed?(_), do: true

  defp maybe_notify_parent_after_sync(socket, msg) do
    if notify_parent_after_sync?(msg), do: notify_parent_after_sync(socket), else: socket
  end

  defp maybe_forward_to_inline_embed(socket, msg) do
    if forward_to_inline_embed?(msg),
      do: forward_to_inline_embed(socket, :update_balance),
      else: socket
  end

  @doc """
  Inline arqade embeds notify the hosting parent on connect so wallet PubSub
  events can be forwarded when the nested LV misses a broadcast.
  """
  def notify_inline_parent(socket) do
    if Phoenix.LiveView.connected?(socket) && socket.assigns[:inline?] && socket.parent_pid do
      send(socket.parent_pid, {:inline_arcade_embed_ready, self()})
    end

    socket
  end

  @doc "Forward a wallet PubSub message to the registered inline arqade embed, if any."
  def forward_to_inline_embed(socket, msg) do
    case socket.assigns[:arcade_embed_pid] do
      pid when is_pid(pid) ->
        send(pid, msg)
        socket

      _ ->
        socket
    end
  end

  @doc """
  Register the nested arqade embed pid on a hosting parent LiveView.
  Monitors the child so stale pids are cleared when the embed remounts.
  """
  def register_inline_embed(socket, pid) when is_pid(pid) do
    if socket.assigns[:arcade_embed_pid] == pid do
      socket
    else
      register_new_inline_embed(socket, pid)
    end
  end

  defp register_new_inline_embed(socket, pid) do
    socket =
      case socket.assigns[:arcade_embed_monitor_ref] do
        ref when is_reference(ref) ->
          Process.demonitor(ref, [:flush])
          socket

        _ ->
          socket
      end

    ref = Process.monitor(pid)

    socket
    |> assign(:arcade_embed_pid, pid)
    |> assign(:arcade_embed_monitor_ref, ref)
  end

  @doc "Clear inline embed registration after the child process exits."
  def clear_inline_embed(socket) do
    socket
    |> assign(:arcade_embed_pid, nil)
    |> assign(:arcade_embed_monitor_ref, nil)
  end

  @doc "Notify the hosting parent LiveView when an inline embed updates wallet assigns locally."
  def notify_parent_wallet_update(socket, new_balance) do
    if socket.assigns[:inline?] && socket.parent_pid do
      send(socket.parent_pid, {:me_file_balance_updated, new_balance})
    end

    socket
  end

  @doc "After sync on an inline embed, push the refreshed balance up to the parent LV."
  def notify_parent_after_sync(socket) do
    case socket.assigns do
      %{inline?: true, current_scope: %{wallet_balance: balance}} when not is_nil(balance) ->
        notify_parent_wallet_update(socket, balance)

      _ ->
        socket
    end
  end

  defp resolve_me_file_id(socket) do
    case socket.assigns[:current_scope] do
      %{user: %{me_file: %{id: me_file_id}}} when is_integer(me_file_id) ->
        me_file_id

      %{user: %{id: user_id}} when is_integer(user_id) ->
        Repo.one(from m in MeFile, where: m.user_id == ^user_id, select: m.id, limit: 1)

      _ ->
        nil
    end
  end

  defp wallet_user(socket) do
    case socket.assigns[:current_scope] do
      %{user: %{id: user_id, me_file: %{id: me_file_id}}} -> {user_id, me_file_id}
      %{user: %{id: user_id}} -> {user_id, nil}
      _ -> nil
    end
  end

  defp scope_user(socket) do
    case socket.assigns[:current_scope] do
      %{true_user: user} when not is_nil(user) -> user
      %{user: user} when not is_nil(user) -> user
      _ -> nil
    end
  end

  defp assign(socket, key, value), do: Phoenix.Component.assign(socket, key, value)

  defp maybe_assign(socket, key, value) do
    if Map.has_key?(socket.assigns, key), do: assign(socket, key, value), else: socket
  end

  defp maybe_refresh_nudges(socket, %{trait_count: trait_count, user: %{me_file: me_file}}) do
    case socket.assigns do
      %{nudges: nudges} ->
        if home_nudges_assign?(nudges) do
          assign(socket, :nudges, Nudges.for_home(me_file, trait_count))
        else
          socket
        end

      _ ->
        socket
    end
  end

  defp maybe_refresh_nudges(socket, _scope), do: socket

  defp home_nudges_assign?([]), do: true
  defp home_nudges_assign?([%Nudges.Nudge{} | _]), do: true
  defp home_nudges_assign?(_), do: false

  # `/wallet` keeps a summary card and paginated ledger in assigns. The global
  # sync hook otherwise only refreshes `wallet_balance` and would leave those
  # stale after an ad collect, tip, or purchase in another tab.
  defp maybe_reload_wallet_ledger(socket) do
    case socket.assigns do
      %{me_file: %{id: me_file_id}, page: page, paginated_entries: _, wallet_summary: _} ->
        reload_wallet_ledger(socket, me_file_id, wallet_ledger_window(socket.assigns, page))

      _ ->
        socket
    end
  end

  # /wallet By day shows the first `ledger_limit` entries; By page shows page
  # `page` of 20.
  defp wallet_ledger_window(%{ledger_view: "day", ledger_limit: limit}, _page), do: {1, limit}
  defp wallet_ledger_window(_assigns, page), do: {page, 20}

  defp reload_wallet_ledger(socket, me_file_id, {page, per_page}) do
    me_file = Repo.get!(MeFile, me_file_id)
    ledger_header = Repo.get_by!(LedgerHeader, me_file_id: me_file.id)
    paginated_entries = Wallets.list_ledger_entries(ledger_header.id, page, per_page)
    summary = Wallets.consumer_wallet_summary(me_file)

    socket
    |> assign(:me_file, me_file)
    |> assign(:ledger_header, ledger_header)
    |> assign(:wallet_summary, summary)
    |> assign(:paginated_entries, paginated_entries)
    |> maybe_put_scope_wallet(summary.available_to_spend, summary.available_to_tip)
  end

  defp maybe_put_scope_wallet(socket, spendable, tippable) do
    case socket.assigns[:current_scope] do
      nil ->
        socket

      scope ->
        assign(socket, :current_scope, Scope.put_wallet(scope, spendable, tippable))
    end
  end

  defp tippable_for_scope(%{available_to_tip: %Decimal{} = tippable}), do: tippable

  defp tippable_for_scope(%{user: %{me_file: %MeFile{} = me_file}}) do
    Wallets.available_to_tip(me_file)
  end

  defp tippable_for_scope(%{user: user}) when not is_nil(user) do
    me_file = Repo.preload(user, :me_file).me_file
    Wallets.available_to_tip(me_file)
  end

  defp tippable_for_scope(_), do: Decimal.new("0.00")

  defp maybe_push_extension_balance(socket, new_balance) do
    if Map.get(socket.assigns, :extension_wallet_push?) && Phoenix.LiveView.connected?(socket) do
      Phoenix.LiveView.push_event(socket, "update-balance", %{
        balance: Decimal.to_string(new_balance, :normal)
      })
    else
      socket
    end
  end

  # The gift is claimed on the acting wallet (`scope.user`). A balance refresh
  # must ask that same wallet. `true_user` is the signed-in account, and while
  # proxying that is a different MeFile, so checking it turns the row back on
  # after a successful claim.
  defp maybe_assign_daily_gift_available(socket) do
    if Map.has_key?(socket.assigns, :daily_gift_available?) do
      case socket.assigns[:current_scope] do
        %{user: %User{} = user} ->
          assign(socket, :daily_gift_available?, Wallets.daily_gift_available?(user))

        _ ->
          socket
      end
    else
      socket
    end
  end
end
