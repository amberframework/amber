defmodule PhoenixBenchWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :phoenix_bench

  # The plugs `mix phx.new --no-html --no-assets --no-ecto` generates for an API endpoint, less the
  # static-file, live-reload and session plugs an API with no assets or cookies does not use.
  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  plug Plug.Parsers,
    parsers: [:json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug PhoenixBenchWeb.Router
end
