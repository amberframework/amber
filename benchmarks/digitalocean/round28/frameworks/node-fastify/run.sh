#!/usr/bin/env bash
# Serves node-fastify from the unpacked tarball directory, in the foreground (exec), so this PID
# is the server. Reads PORT, MODE (tls|plain), TLS_CERT, TLS_KEY, BIND. One Node.js process
# (the target has one vCPU), NODE_ENV=production, Fastify's logger off.
set -euo pipefail
cd "$(dirname "$0")"
export PORT="${PORT:?PORT is required}" MODE="${MODE:-tls}" NODE_ENV=production
if [ "$MODE" = "tls" ]; then
  : "${TLS_CERT:?TLS_CERT is required in tls mode}" "${TLS_KEY:?TLS_KEY is required in tls mode}"
  export BIND="${BIND:-0.0.0.0}"
else
  export BIND="${BIND:-127.0.0.1}"
fi
exec ./runtime/bin/node server.js
