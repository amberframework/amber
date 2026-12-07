import Config

# Phoenix's generated prod.exs: force SSL (HSTS) and trust X-Forwarded-Proto from the proxy, so
# the Caddy row (plain HTTP on loopback with `X-Forwarded-Proto: https`) is served, not redirected.
config :phoenix_bench, PhoenixBenchWeb.Endpoint, force_ssl: [rewrite_on: [:x_forwarded_proto]]

# Production log level: warnings and errors only, so no line is written per request.
config :logger, level: :warning
