defmodule PhoenixBench.MixProject do
  use Mix.Project

  def project do
    [
      app: :phoenix_bench,
      version: "0.1.0",
      elixir: "~> 1.20",
      elixirc_paths: ["lib"],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      # Phoenix's deployment guide (Deploying with Releases): `mix release` bundles ERTS, so the
      # target runs the release with no Erlang or Elixir installed.
      releases: [phoenix_bench: [include_executables_for: [:unix], include_erts: true]]
    ]
  end

  def application do
    [mod: {PhoenixBench.Application, []}, extra_applications: [:logger]]
  end

  # Exact versions; mix.lock records each package's checksum and Hex verifies it on fetch.
  defp deps do
    [
      {:phoenix, "== 1.8.17"},
      {:bandit, "== 1.15.0"},
      {:jason, "== 1.4.5"},
      {:ecto, "== 3.15.0"}
    ]
  end
end
