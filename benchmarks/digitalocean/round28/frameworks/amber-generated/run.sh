#!/usr/bin/env bash
# Serves Amber as generated from the unpacked tarball directory, in the foreground (exec), so this PID
# is the server. Reads PORT, MODE (tls|plain), TLS_CERT, TLS_KEY, BIND. It sets only the environment
# the generated README names (AMBER_ENV, the port and host, the secret key base, the certificate
# files); every other setting is the generated config/environments/production.yml.
set -euo pipefail
cd "$(dirname "$0")"
export AMBER_ENV=production
export AMBER_SERVER_PORT="${PORT:?PORT is required}"
MODE="${MODE:-tls}"
if [ "$MODE" = "tls" ]; then
  export AMBER_SERVER_SSL_KEY_FILE="${TLS_KEY:?TLS_KEY is required in tls mode}"
  export AMBER_SERVER_SSL_CERT_FILE="${TLS_CERT:?TLS_CERT is required in tls mode}"
  export AMBER_SERVER_HOST="${BIND:-0.0.0.0}"
else
  # Plain HTTP/1.1 on loopback behind Caddy, which sends X-Forwarded-Proto https; the generated
  # server.trusted_proxies trusts loopback.
  unset AMBER_SERVER_SSL_KEY_FILE AMBER_SERVER_SSL_CERT_FILE
  export AMBER_SERVER_HOST="${BIND:-127.0.0.1}"
fi
# Production refuses to start without a secret key base; a fresh one per run.
if [ -z "${AMBER_SERVER_SECRET_KEY_BASE:-}" ]; then
  AMBER_SERVER_SECRET_KEY_BASE="$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')"
  export AMBER_SERVER_SECRET_KEY_BASE
fi
export LD_LIBRARY_PATH="$PWD/lib"
exec ./bin/amber_generated
