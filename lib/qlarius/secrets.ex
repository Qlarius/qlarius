defmodule Qlarius.Secrets do
  @moduledoc """
  Fetches secrets from AWS Systems Manager Parameter Store.

  In production, secrets are fetched from AWS SSM.
  In development, falls back to environment variables.

  Secrets are cached in memory to avoid repeated AWS API calls.
  """

  use GenServer
  require Logger

  @cache_table :secrets_cache

  # Client API
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  # Server Callbacks
  @impl true
  def init(_opts) do
    :ets.new(@cache_table, [:set, :public, :named_table, read_concurrency: true])
    Logger.info("Secrets cache initialized")
    {:ok, %{}}
  end

  @doc """
  Fetches Twilio configuration from Parameter Store or environment variables.
  Uses cache if available. Use `fetch_twilio_config_no_cache/0` during boot.

  Returns a map with keys: account_sid, auth_token, verify_service_sid
  """
  def fetch_twilio_config do
    case get_from_cache(:twilio_config) do
      {:ok, config} ->
        config

      :miss ->
        config = fetch_twilio_config_from_source()
        put_in_cache(:twilio_config, config, ttl_seconds: 300)
        config
    end
  end

  @doc """
  Fetches Twilio config without cache. Safe to call during boot (runtime.exs).
  """
  def fetch_twilio_config_no_cache do
    fetch_twilio_config_from_source()
  end

  @doc """
  Fetches the encryption key (CLOAK_KEY) from Parameter Store or environment.
  Uses cache if available. Use `fetch_cloak_key_no_cache/0` during boot.
  """
  def fetch_cloak_key do
    case get_from_cache(:cloak_key) do
      {:ok, key} ->
        key

      :miss ->
        key = fetch_cloak_key_from_source()
        put_in_cache(:cloak_key, key, ttl_seconds: 3600)
        key
    end
  end

  @doc """
  Fetches Cloak key without cache. Safe to call during boot (runtime.exs).
  """
  def fetch_cloak_key_no_cache do
    fetch_cloak_key_from_source()
  end

  @doc """
  Fetches Sendblue messaging config without cache. Safe to call during boot (runtime.exs).
  """
  def fetch_sendblue_config_no_cache do
    fetch_sendblue_config_from_source()
  end

  defp fetch_sendblue_config_from_source do
    if use_aws_ssm?() do
      %{
        api_key_id:
          fetch_optional_parameter("/qlarius/sendblue/api-key-id") ||
            System.get_env("SENDBLUE_API_KEY_ID", ""),
        api_secret:
          fetch_optional_parameter("/qlarius/sendblue/api-secret") ||
            System.get_env("SENDBLUE_API_SECRET", ""),
        webhook_secret:
          fetch_optional_parameter("/qlarius/sendblue/webhook-secret") ||
            System.get_env("SENDBLUE_WEBHOOK_SECRET", "")
      }
    else
      %{
        api_key_id: System.get_env("SENDBLUE_API_KEY_ID", ""),
        api_secret: System.get_env("SENDBLUE_API_SECRET", ""),
        webhook_secret: System.get_env("SENDBLUE_WEBHOOK_SECRET", "")
      }
    end
  end

  defp fetch_optional_parameter(name) do
    case fetch_parameter(name) do
      {:ok, value} -> value
      _ -> nil
    end
  end

  defp fetch_twilio_config_from_source do
    if use_aws_ssm?() do
      fetch_from_aws_ssm()
    else
      fetch_from_env_vars()
    end
  end

  defp fetch_cloak_key_from_source do
    if use_aws_ssm?() do
      case fetch_parameter("/qlarius/cloak-key") do
        {:ok, key} ->
          Base.decode64!(key)

        {:error, _} ->
          raise "CLOAK_KEY not found in AWS Parameter Store"
      end
    else
      case System.get_env("CLOAK_KEY") do
        nil -> raise "CLOAK_KEY environment variable not set"
        key -> Base.decode64!(key)
      end
    end
  end

  @doc false
  def aws_ssm_enabled? do
    case System.get_env("QLARIUS_USE_AWS_SSM") do
      value when value in ~w(true 1) -> true
      value when value in ~w(false 0) -> false
      _ -> aws_ssm_enabled_by_default?()
    end
  end

  defp aws_ssm_enabled_by_default? do
    on_paas_platform?() == false &&
      paas_secrets_in_env?() == false &&
      System.get_env("AWS_REGION") not in [nil, ""]
  end

  defp on_paas_platform? do
    System.get_env("GIGALIXIR_APP_NAME") not in [nil, ""] ||
      System.get_env("DYNO") not in [nil, ""]
  end

  defp paas_secrets_in_env? do
    System.get_env("TWILIO_ACCOUNT_SID") not in [nil, ""] ||
      System.get_env("CLOAK_KEY") not in [nil, ""]
  end

  defp use_aws_ssm?, do: aws_ssm_enabled?()

  defp fetch_from_aws_ssm do
    Logger.info("Fetching Twilio credentials from AWS Parameter Store")

    with {:ok, account_sid} <- fetch_parameter("/qlarius/twilio/account-sid"),
         {:ok, auth_token} <- fetch_parameter("/qlarius/twilio/auth-token"),
         {:ok, verify_sid} <- fetch_parameter("/qlarius/twilio/verify-service-sid") do
      %{
        account_sid: account_sid,
        auth_token: auth_token,
        verify_service_sid: verify_sid
      }
    else
      {:error, reason} ->
        Logger.error("Failed to fetch Twilio config from AWS: #{inspect(reason)}")
        raise "Failed to fetch Twilio credentials from AWS Parameter Store"
    end
  end

  defp fetch_from_env_vars do
    Logger.info("Fetching Twilio credentials from environment variables")

    %{
      account_sid: System.get_env("TWILIO_ACCOUNT_SID", ""),
      auth_token: System.get_env("TWILIO_AUTH_TOKEN", ""),
      verify_service_sid: System.get_env("TWILIO_VERIFY_SERVICE_SID", "")
    }
  end

  defp fetch_parameter(name) do
    try do
      result =
        ExAws.SSM.get_parameter(name, with_decryption: true)
        |> ExAws.request()

      case result do
        {:ok, %{"Parameter" => %{"Value" => value}}} ->
          {:ok, value}

        {:error, {:http_error, 400, %{body: body}}} ->
          Logger.error("Parameter #{name} not found: #{body}")
          {:error, :not_found}

        {:error, reason} ->
          Logger.error("Failed to fetch parameter #{name}: #{inspect(reason)}")
          {:error, reason}
      end
    rescue
      e ->
        Logger.error("Exception fetching parameter #{name}: #{inspect(e)}")
        {:error, :exception}
    end
  end

  defp get_from_cache(key) do
    try do
      case :ets.lookup(@cache_table, key) do
        [{^key, value, expires_at}] ->
          if System.system_time(:second) < expires_at do
            {:ok, value}
          else
            :ets.delete(@cache_table, key)
            :miss
          end

        [] ->
          :miss
      end
    rescue
      ArgumentError ->
        :miss
    end
  end

  defp put_in_cache(key, value, opts) do
    try do
      ttl = Keyword.get(opts, :ttl_seconds, 300)
      expires_at = System.system_time(:second) + ttl
      :ets.insert(@cache_table, {key, value, expires_at})
    rescue
      ArgumentError ->
        Logger.warning("Secrets cache not available, skipping cache write")
        :ok
    end
  end
end
