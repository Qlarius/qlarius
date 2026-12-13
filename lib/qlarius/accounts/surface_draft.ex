defmodule Qlarius.Accounts.SurfaceDraft do
  @moduledoc false

  @zero Decimal.new("0")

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
