import Config
config :qlarius, Oban, testing: :manual

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :qlarius, Qlarius.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "qlarius_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :qlarius, QlariusWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "5HsMlQK87KtrnZivmFbN6hlNaWEQhaacWTic5ugEhIXTCz9DkGrEf+J56H+hboxA",
  server: false

# Copyable public links use https://localhost:4001 locally (see Qlarius.Qlink.Urls.public_app_url/1).
config :qlarius, public_app_host: "localhost:4001", public_app_scheme: "https"

# In test we don't send emails
config :qlarius, Qlarius.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Builder search caches the trait list. Tests insert traits and expect to find them immediately.
config :qlarius, :trait_search_cache, false

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# AuthSheet rate limits off by default in test — individual tests
# that exercise the rate-limiter opt back in via
# `Application.put_env/3` + `on_exit/1`. See
# `Qlarius.Auth.RateLimit`.
config :qlarius, :auth_rate_limit, enabled?: false

config :qlarius, :in_app_browser_escape, enabled: true, auto_attempt: false

# Qai routes all provider HTTP through a Req.Test stub; tests set per-process
# expectations with Req.Test.stub(Qlarius.Qai.Anthropic, ...).
config :qlarius, :qai,
  anthropic_api_key: "test-key",
  req_options: [plug: {Req.Test, Qlarius.Qai.Anthropic}]

config :qlarius, :qai_messaging,
  adapter: Qlarius.Qai.Messaging.Adapters.Local,
  allow_local_webhooks: true,
  phone_number: "+15550100724",
  sendblue_api_key_id: "test-sb-key",
  sendblue_api_secret: "test-sb-secret",
  sendblue_webhook_secret: "test-sb-webhook-secret",
  daily_proactive_limit: 180,
  handshake_bubble_delay_ms: 0,
  req_options: [plug: {Req.Test, Qlarius.Qai.Messaging.Adapters.Sendblue}, retry: false]

# Feed and image downloads for content imports go through a Req.Test stub.
config :qlarius, :content_import,
  req_options: [plug: {Req.Test, Qlarius.Tiqit.Arcade.ImportHttp}, retry: false]
