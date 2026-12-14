defmodule Qlarius.Accounts.SurfaceDraft do
  @moduledoc false

  @zero Decimal.new("0")
  @ticket_table :qlarius_surface_resume_tickets
  @ticket_prefix "r1:"
  @default_ttl_seconds 600

  def ticket_table, do: @ticket_table

  @doc """
  Stashes a valid resume string under a short-lived, single-use ticket so it
  survives the post-auth reconnect once and can never replay on page refresh.
  """
  def stash_resume(raw, opts \\ [])

  def stash_resume(raw, opts) when is_binary(raw) do
    case decode(raw) do
      :ignore ->
        nil

      _decoded ->
        ensure_ticket_table()
        ttl = Keyword.get(opts, :ttl_seconds, @default_ttl_seconds)
        expires_at = System.system_time(:second) + ttl

        ticket =
          @ticket_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

        :ets.insert(@ticket_table, {ticket, raw, expires_at})
        ticket
    end
  end

  def stash_resume(_, _), do: nil

  @doc """
  Reads a single-use resume ticket without consuming it. Legacy raw strings
  (without the ticket prefix) are ignored so stale session cookies cannot
  re-trigger old drawer or tip resumes.
  """
  def peek_resume(@ticket_prefix <> _ = ticket) do
    ensure_ticket_table()
    now = System.system_time(:second)

    case :ets.lookup(@ticket_table, ticket) do
      [{^ticket, raw, expires_at}] when expires_at > now ->
        raw

      [{^ticket, _raw, _expired}] ->
        :ets.delete(@ticket_table, ticket)
        nil

      _ ->
        nil
    end
  end

  def peek_resume(_), do: nil

  @doc """
  Atomically consumes a single-use resume ticket. Returns `{:ok, raw}` on the
  first valid read and `:error` thereafter or once expired.
  """
  def consume_resume(@ticket_prefix <> _ = ticket) do
    ensure_ticket_table()
    now = System.system_time(:second)

    case :ets.take(@ticket_table, ticket) do
      [{^ticket, raw, expires_at}] when expires_at > now -> {:ok, raw}
      _ -> :error
    end
  end

  def consume_resume(_), do: :error

  def sweep(now \\ System.system_time(:second)) do
    if :ets.whereis(@ticket_table) != :undefined do
      match_spec = [{{:_, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}]
      :ets.select_delete(@ticket_table, match_spec)
    else
      0
    end
  end

  defp ensure_ticket_table do
    case :ets.whereis(@ticket_table) do
      :undefined ->
        try do
          :ets.new(@ticket_table, [:set, :public, :named_table, read_concurrency: true])
        rescue
          ArgumentError -> :ok
        end

      _ref ->
        :ok
    end
  end

  def encode(:drawer, recipient_id) when is_integer(recipient_id), do: "drawer:#{recipient_id}"
  def encode(:tiqit, class_id) when is_integer(class_id), do: "tiqit:#{class_id}"
  def encode(:gift, token) when is_binary(token) and token != "", do: "gift:#{token}"
  def encode(:share, token) when is_binary(token) and token != "", do: "share:#{token}"
  def encode(_kind, _id), do: nil

  def encode(:tip, recipient_id, amount) when is_integer(recipient_id) do
    case Decimal.cast(amount) do
      {:ok, amount} ->
        if Decimal.compare(amount, @zero) == :gt, do: "tip:#{recipient_id}:#{amount}", else: nil

      :error ->
        nil
    end
  end

  def encode(_kind, _id, _amount), do: nil

  def decode(raw) when is_binary(raw) do
    case String.split(raw, ":", parts: 3) do
      ["tip", id, amount] ->
        with {recipient_id, ""} <- Integer.parse(id),
             {:ok, amount} <- Decimal.cast(amount),
             true <- Decimal.compare(amount, @zero) == :gt do
          {:tip, recipient_id, amount}
        else
          _ -> :ignore
        end

      ["drawer", id] ->
        case Integer.parse(id) do
          {recipient_id, ""} -> {:drawer, recipient_id}
          _ -> :ignore
        end

      ["tiqit", id] ->
        case Integer.parse(id) do
          {class_id, ""} -> {:tiqit, class_id}
          _ -> :ignore
        end

      ["gift", token] when token != "" ->
        {:gift, token}

      ["share", token] when token != "" ->
        {:share, token}

      _ ->
        :ignore
    end
  end

  def decode(_), do: :ignore

  def tip_step(offer) when is_map(offer) do
    allowed = offer.allowed
    requested = offer.requested

    %{
      confirm?: true,
      submitted?: false,
      amount: allowed,
      wallet: offer.wallet,
      short?: Decimal.compare(allowed, requested) == :lt,
      ads?: Decimal.compare(allowed, @zero) != :gt
    }
  end

  def drawer_step(offer_count, essentials_open?) when is_integer(offer_count) do
    cond do
      offer_count > 0 ->
        %{open_drawer?: true, collect?: false, fallback: nil}

      essentials_open? ->
        %{open_drawer?: false, collect?: false, fallback: :essentials}

      true ->
        %{open_drawer?: false, collect?: false, fallback: :publisher}
    end
  end

  def tiqit_step(owned?) when is_boolean(owned?) do
    if owned? do
      %{open_owned?: true, confirm?: false, charge?: false}
    else
      %{open_owned?: false, confirm?: true, charge?: false}
    end
  end

  def invitation_step(:active_gift), do: %{payment?: false, step: :claim}
  def invitation_step(:active_share), do: %{payment?: false, step: :show_access}
  def invitation_step(:redeemed), do: %{payment?: false, step: :reopen}
  def invitation_step(:expired_share), do: %{payment?: false, step: :explain_expiry}
  def invitation_step(:revoked), do: %{payment?: false, step: :explain_closed}
  def invitation_step(_), do: %{payment?: false, step: :ignore}
end
