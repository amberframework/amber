#!/usr/bin/env bash
# Serves kemal from the unpacked tarball directory, in the foreground (exec), so this PID is the
# server. Reads PORT, MODE (tls|plain), TLS_CERT, TLS_KEY, BIND. KEMAL_ENV=production, request
# logging off (set in the app), one process (Crystal's default single-threaded runtime).
set -euo pipefail
cd "$(dirname "$0")"
export PORT="${PORT:?PORT is required}" MODE="${MODE:-tls}" KEMAL_ENV=production
if [ "$MODE" = "tls" ]; then
  : "${TLS_CERT:?TLS_CERT is required in tls mode}" "${TLS_KEY:?TLS_KEY is required in tls mode}"
  export BIND="${BIND:-0.0.0.0}"
else
  export BIND="${BIND:-127.0.0.1}"
fi
export LD_LIBRARY_PATH="$PWD/lib"
exec ./bin/kemal_server
