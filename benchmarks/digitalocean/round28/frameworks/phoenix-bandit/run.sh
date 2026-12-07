#!/usr/bin/env bash
# Runs the Phoenix + Bandit release from the unpacked tarball directory, in the foreground; the
# server's process tree is rooted at this script's PID (exec: release script -> erlexec -> beam.smp).
# Environment (frameworks/INTERFACE.md): PORT, MODE (tls|plain), TLS_CERT, TLS_KEY, BIND.
set -euo pipefail
cd "$(dirname "$0")"
: "${PORT:?PORT is required}"
export MODE="${MODE:-tls}"
case "$MODE" in
  tls) : "${TLS_CERT:?TLS_CERT is required for MODE=tls}" "${TLS_KEY:?TLS_KEY is required for MODE=tls}"
       export BIND="${BIND:-0.0.0.0}" ;;
  plain) export BIND="${BIND:-127.0.0.1}" ;;
  *) echo "MODE must be tls or plain" >&2; exit 2 ;;
esac
export PORT
# Phoenix's release guide: PHX_SERVER=true starts the endpoint; secrets come from the environment.
export PHX_SERVER=true
# Elixir's launcher script uses a shell variable named MODE itself, so the app reads R28_MODE.
export R28_MODE="$MODE"; unset MODE
export SECRET_KEY_BASE="${SECRET_KEY_BASE:-$(od -An -tx1 -N64 /dev/urandom | tr -d ' \n')}"
export RELEASE_TMP="${RELEASE_TMP:-${TMPDIR:-/tmp}}"
exec ./release/bin/phoenix_bench start
