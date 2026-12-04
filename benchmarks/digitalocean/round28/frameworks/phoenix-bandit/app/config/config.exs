import Config

config :phoenix_bench, PhoenixBenchWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  render_errors: [formats: [json: PhoenixBenchWeb.ErrorJSON], layout: false]

config :phoenix, :json_library, Jason

# Request logging off (AC6 interface): Phoenix's per-request log lines come from its telemetry
# logger; turning it off removes them without touching the telemetry events themselves.
config :phoenix, :logger, false

import_config "#{config_env()}.exs"
