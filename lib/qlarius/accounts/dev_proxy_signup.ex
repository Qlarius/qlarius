defmodule Qlarius.Accounts.DevProxySignup do
  @moduledoc """
  Preview signup on the trigger phone `555-123-4568`.

  Locally, `bypass_phone_verification` plus `:dev_proxy_signup` accepts
  `000000` and attaches the new user under the configured alias. The
  catch phone is ignored.

  In production the same digits skip carrier checks and send the OTP to
  `PROXY_ACCOUNT_ADMIN_MOBILE_CATCH`, but only when that number belongs
  to an admin. Otherwise the trigger is an invalid number and nothing
  is sent. The trigger phone is never persisted.
  """

  alias Qlarius.Accounts
  alias Qlarius.Accounts.User
  alias Qlarius.Auth

  @default_trigger "5551234568"

  @type resolve_result ::
          {:ok, User.t()} | {:error, :true_user_missing} | :invalid | :ignore
  @type otp_destination :: {:ok, String.t()} | :dev | :invalid | :ignore

  def enabled? do
    Application.get_env(:qlarius, :bypass_phone_verification, false) == true and
      not is_nil(config())
  end

  @doc """
  Parent for a preview signup.

  Dev hook: the configured alias. Production: the admin who owns the
  catch phone. `:invalid` when the digits match but no parent is
  available. `:ignore` for every other number.
  """
  @spec resolve_true_user(term()) :: resolve_result()
  def resolve_true_user(phone) do
    cond do
      not trigger?(phone) ->
        :ignore

      enabled?() ->
        %{true_user_alias: user_alias} = config()

        case Accounts.get_user_by_alias(user_alias) do
          %User{} = user -> {:ok, user}
          nil -> {:error, :true_user_missing}
        end

      true ->
        case admin_for_catch() do
          {:ok, user} -> {:ok, user}
          :invalid -> :invalid
        end
    end
  end

  @doc """
  Where to send and check the OTP for this phone.

  `:dev` keeps the local bypass on the typed number. `{:ok, e164}` is
  the admin catch phone. `:invalid` matches the trigger with no usable
  catch. `:ignore` is a normal number.
  """
  @spec otp_destination(term()) :: otp_destination()
  def otp_destination(phone) do
    cond do
      not trigger?(phone) ->
        :ignore

      enabled?() ->
        :dev

      true ->
        case {admin_for_catch(), catch_phone()} do
          {{:ok, _user}, destination} when is_binary(destination) -> {:ok, destination}
          _ -> :invalid
        end
    end
  end

  @doc """
  True when `phone` is the trigger and a preview parent exists. Callers
  must not persist that number on the new user.
  """
  def omit_persisted_phone?(phone) do
    trigger?(phone) and (enabled?() or match?({:ok, %User{}}, admin_for_catch()))
  end

  def missing_true_user_message do
    case config() do
      %{true_user_alias: user_alias} ->
        "Parent user #{user_alias} was not found. Create that account first, then retry."

      _ ->
        "Parent user for proxy signup was not found. Create that account first, then retry."
    end
  end

  defp trigger?(phone), do: digits_match?(phone, trigger_digits())

  defp trigger_digits do
    case config() do
      %{trigger_phone: trigger} -> normalize_digits(trigger)
      _ -> @default_trigger
    end
  end

  defp catch_phone do
    case Application.get_env(:qlarius, :proxy_account_admin_mobile_catch) do
      phone when is_binary(phone) ->
        case String.trim(phone) do
          "" -> nil
          trimmed -> Auth.normalize_phone(trimmed)
        end

      _ ->
        nil
    end
  end

  defp admin_for_catch do
    case catch_phone() do
      nil ->
        :invalid

      phone ->
        case Auth.get_user_by_phone(phone) do
          %User{role: "admin"} = user -> {:ok, user}
          _ -> :invalid
        end
    end
  end

  defp config do
    case Application.get_env(:qlarius, :dev_proxy_signup) do
      opts when is_list(opts) ->
        trigger = Keyword.get(opts, :trigger_phone)
        user_alias = Keyword.get(opts, :true_user_alias)
        build_config(trigger, user_alias)

      %{trigger_phone: trigger, true_user_alias: user_alias} ->
        build_config(trigger, user_alias)

      _ ->
        nil
    end
  end

  defp build_config(trigger, user_alias) do
    if present?(trigger) and present?(user_alias) do
      %{trigger_phone: trigger, true_user_alias: user_alias}
    else
      nil
    end
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_), do: false

  defp digits_match?(phone, trigger) do
    digits = normalize_digits(phone)
    digits != "" and digits == normalize_digits(trigger)
  end

  defp normalize_digits(phone) when is_binary(phone) do
    digits = String.replace(phone, ~r/\D/, "")

    if String.length(digits) == 11 and String.starts_with?(digits, "1") do
      String.slice(digits, 1, 10)
    else
      digits
    end
  end

  defp normalize_digits(_), do: ""
end
