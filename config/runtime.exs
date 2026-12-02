import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/qlarius start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :qlarius, QlariusWeb.Endpoint, server: true
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  bucket = System.get_env("AWS_BUCKET_NAME")
  region = System.get_env("AWS_REGION")

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :qlarius, Qlarius.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6

  config :waffle,
    storage: Waffle.Storage.S3,
    bucket: bucket,
    asset_host: "https://#{bucket}.s3.#{region}.amazonaws.com"

  config :ex_aws,
    json_codec: Jason,
    access_key_id: System.get_env("AWS_ACCESS_KEY_ID"),
    secret_access_key: System.get_env("AWS_SECRET_ACCESS_KEY"),
    region: region,
    s3: [
      scheme: "https://",
      host: "s3.#{region}.amazonaws.com",
      region: region,
      bucket: bucket
    ]

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"
  port = String.to_integer(System.get_env("PORT") || "4000")

  # Canonical user-facing origin (referral links, gifts, Endpoint.url/0).
  # PHX_HOST may still be the Gigalixir deployment hostname; public links use
  # :public_app_host from config/config.exs (default qadabra.app).
  endpoint_host =
    case Application.get_env(:qlarius, :public_app_host) do
      public when is_binary(public) and public != "" -> public
      _ -> host
    end

  config :qlarius, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # Extra Chrome extension IDs (comma-separated) that pages may message
  # and that CORS accepts — e.g. an unpacked dev build pointed at prod.
  # Appended to the store ID from config/config.exs. Safari and Firefox
  # will get their own vars when those extensions exist.
  extra_chrome_extension_ids =
    (System.get_env("QADABRA_CHROME_EXTENSION_IDS") || "")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn
      "chrome-extension://" <> _ = origin -> origin
      id -> "chrome-extension://" <> id
    end)

  if extra_chrome_extension_ids != [] do
    config :qlarius,
      cors_extension_ids:
        Enum.uniq(
          Application.get_env(:qlarius, :cors_extension_ids, []) ++ extra_chrome_extension_ids
        )
  end

  config :qlarius, QlariusWeb.Endpoint,
    url: [host: endpoint_host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :qlarius, QlariusWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :qlarius, QlariusWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Configuring the mailer
  #
  # In production you need to configure the mailer to use a different adapter.
  # Also, you may need to configure the Swoosh API client of your choice if you
  # are not using SMTP. Here is an example of the configuration:
  #
  #     config :qlarius, Qlarius.Mailer,
  #       adapter: Swoosh.Adapters.Mailgun,
  #       api_key: System.get_env("MAILGUN_API_KEY"),
  #       domain: System.get_env("MAILGUN_DOMAIN")
  #
  # For this example you need include a HTTP client required by Swoosh API client.
  # Swoosh supports Hackney and Finch out of the box:
  #
  #     config :swoosh, :api_client, Swoosh.ApiClient.Hackney
  #
  # See https://hexdocs.pm/swoosh/Swoosh.html#module-installation for details.

  # Fetch secrets from AWS Parameter Store (no cache during boot)
  twilio_config = Qlarius.Secrets.fetch_twilio_config_no_cache()
  cloak_key = Qlarius.Secrets.fetch_cloak_key_no_cache()

  config :qlarius, Qlarius.Services.Twilio,
    account_sid: twilio_config.account_sid,
    auth_token: twilio_config.auth_token,
    verify_service_sid: twilio_config.verify_service_sid

  config :qlarius, Qlarius.Vault,
    ciphers: [
      default: {
        Cloak.Ciphers.AES.GCM,
        tag: "AES.GCM.V1", key: cloak_key, iv_length: 12
      }
    ]

  config :qlarius,
    vapid_public_key: System.get_env("VAPID_PUBLIC_KEY"),
    vapid_private_key: System.get_env("VAPID_PRIVATE_KEY"),
    vapid_subject: "mailto:support@qlarius.com"

  config :qlarius, :in_app_browser_escape,
    enabled: System.get_env("QLARIUS_IN_APP_BROWSER_ESCAPE") in ~w(true 1),
    auto_attempt: false
end

# VAPID keys for push notifications (all environments)
config :qlarius,
  vapid_public_key: System.get_env("VAPID_PUBLIC_KEY"),
  vapid_private_key: System.get_env("VAPID_PRIVATE_KEY"),
  vapid_subject: System.get_env("VAPID_SUBJECT", "mailto:support@qlarius.com")

# YouTube Data API v3 — used by the Tiqit Arcade YouTube import wizard
# (see /creators_cont/:id/catalogs/new). Get a key at:
#   https://console.cloud.google.com → APIs & Services → enable
#   "YouTube Data API v3" → Credentials → Create API key.
# Quota: 10,000 units/day (free). One channel of ≤50 videos = ~3 units.
config :qlarius, :youtube, api_key: System.get_env("YOUTUBE_DATA_API_KEY")

# Qai: pooled provider key for two-sided anonymity (the provider sees only
# Qadabra's org account plus ephemeral session ids). Model tiers override the
# defaults in Qlarius.Qai.Router when set. Test env keeps its Req.Test stub
# config from config/test.exs.
if config_env() != :test do
  config :qlarius, :qai,
    anthropic_api_key: System.get_env("ANTHROPIC_API_KEY"),
    models: [
      cheap: System.get_env("QAI_CHEAP_MODEL", "claude-haiku-4-5"),
      frontier: System.get_env("QAI_FRONTIER_MODEL", "claude-sonnet-4-6")
    ]

  sendblue_config = Qlarius.Secrets.fetch_sendblue_config_no_cache()

  qai_messaging_adapter =
    cond do
      config_env() == :prod ->
        Qlarius.Qai.Messaging.Adapters.Sendblue

      System.get_env("QAI_MESSAGING_ADAPTER") == "sendblue" ->
        Qlarius.Qai.Messaging.Adapters.Sendblue

      true ->
        Qlarius.Qai.Messaging.Adapters.Local
    end

  qai_daily_proactive_limit =
    case Integer.parse(String.trim(System.get_env("QAI_DAILY_PROACTIVE_LIMIT") || "")) do
      {n, ""} when n > 0 -> n
      _ -> 180
    end

  qai_daily_llm_turn_limit =
    case Integer.parse(String.trim(System.get_env("QAI_DAILY_LLM_TURN_LIMIT") || "")) do
      {n, ""} when n > 0 -> n
      _ -> 20
    end

  qai_messages_tier =
    case String.downcase(String.trim(System.get_env("QAI_MESSAGES_TIER") || "")) do
      "cheap" -> :cheap
      _ -> :frontier
    end

  qai_phone_number =
    case String.trim(System.get_env("QAI_PHONE_NUMBER") || "") do
      "" -> if(config_env() == :prod, do: nil, else: "+15550100724")
      phone -> phone
    end

  config :qlarius, :qai_messaging,
    adapter: qai_messaging_adapter,
    allow_local_webhooks: config_env() != :prod,
    phone_number: qai_phone_number,
    sendblue_api_key_id: sendblue_config.api_key_id,
    sendblue_api_secret: sendblue_config.api_secret,
    sendblue_webhook_secret: sendblue_config.webhook_secret,
    daily_proactive_limit: qai_daily_proactive_limit,
    daily_llm_turn_limit: qai_daily_llm_turn_limit,
    messages_tier: qai_messages_tier,
    messages_max_tokens: 300
end

# Preview signup (555-123-4568) texts this admin phone instead of the
# typed number. Empty or missing leaves the trigger as an invalid number.
catch_phone =
  case String.trim(System.get_env("PROXY_ACCOUNT_ADMIN_MOBILE_CATCH") || "") do
    "" -> nil
    phone -> phone
  end

config :qlarius, :proxy_account_admin_mobile_catch, catch_phone

# Configure web_push_encryption library
config :web_push_encryption, :vapid_details,
  subject: System.get_env("VAPID_SUBJECT", "mailto:support@qlarius.com"),
  public_key: System.get_env("VAPID_PUBLIC_KEY"),
  private_key: System.get_env("VAPID_PRIVATE_KEY")
