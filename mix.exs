defmodule Qlarius.MixProject do
  use Mix.Project

  def project do
    [
      app: :qlarius,
      version: "0.1.0",
      elixir: ">= 1.15.0",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      listeners: [Phoenix.CodeReloader],
      compilers: [:phoenix_live_view] ++ Mix.compilers()
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Qlarius.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.9"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.15"},
      {:postgrex, "~> 0.23"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5.3", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:swoosh, "~> 1.31"},
      {:req, "~> 0.7"},
      {:floki, "~> 0.37"},
      {:mdex, "~> 0.15"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 0.26"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.11"},
      {:faker, "~> 0.18.0"},
      {:nimble_csv, "~> 1.2"},
      {:cors_plug, "~> 3.0"},
      {:waffle_ecto, "~> 0.1.0"},
      {:waffle, "~> 2.1"},
      {:ex_aws, "~> 2.8"},
      {:ex_aws_s3, "~> 2.0"},
      {:hackney, "~> 4.15"},
      {:plug, "~> 1.21"},
      {:httpoison, "~> 3.0", override: true},
      {:sweet_xml, "~> 0.6"},
      {:tidewave, "~> 0.4", only: [:dev]},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false},
      {:stream_data, "~> 1.1", only: [:dev, :test]},
      {:tzdata, "~> 1.2"},
      {:timex, "~> 3.7"},
      {:oban, "~> 2.19"},
      {:igniter, "~> 0.5", only: [:dev]},
      {:bcrypt_elixir, "~> 3.0"},
      {:cloak_ecto, "~> 1.3"},
      {:ex_phone_number, "~> 0.4"},
      {:hammer, "~> 6.2"},
      {:ex_aws_ssm, "~> 2.0"},
      {:web_push_encryption, "~> 0.3"},
      {:eqrcode, "~> 0.2"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["tailwind qlarius", "esbuild qlarius"],
      "assets.deploy": [
        "tailwind qlarius --minify",
        "esbuild qlarius --minify",
        "cmd find priv/static/demosite -maxdepth 1 -mindepth 1 -type d ! -name local_news -exec rm -rf {} +",
        "phx.digest"
      ],
      precommit: ["compile --warning-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end
end
