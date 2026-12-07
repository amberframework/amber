#!/usr/bin/env bash
# Serves Caddy from the unpacked tarball directory, in the foreground (exec), so this PID is the
# server. Reads PORT, UPSTREAM_PORT, TLS_CERT, TLS_KEY and BIND (default 0.0.0.0). The framework
# behind it runs with MODE=plain on 127.0.0.1:UPSTREAM_PORT.
set -euo pipefail
cd "$(dirname "$0")"
export PORT="${PORT:?PORT is required}" UPSTREAM_PORT="${UPSTREAM_PORT:?UPSTREAM_PORT is required}"
export TLS_CERT="${TLS_CERT:?TLS_CERT is required}" TLS_KEY="${TLS_KEY:?TLS_KEY is required}"
export BIND="${BIND:-0.0.0.0}"
# Caddy keeps its state under XDG directories; keep them inside the unpacked directory.
export XDG_DATA_HOME="$PWD/state/data" XDG_CONFIG_HOME="$PWD/state/config" HOME="$PWD/state"
mkdir -p "$XDG_DATA_HOME" "$XDG_CONFIG_HOME"
exec ./bin/caddy run --config Caddyfile --adapter caddyfile
