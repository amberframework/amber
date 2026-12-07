#!/usr/bin/env bash
# Runs Rails + Puma from the unpacked tarball directory, in the foreground; `exec` makes this
# PID the Puma process (single mode, so the server's process tree is this one process).
# Environment (frameworks/INTERFACE.md): PORT, MODE (tls|plain), TLS_CERT, TLS_KEY, BIND.
set -euo pipefail
cd "$(dirname "$0")"
DIR="$PWD"
: "${PORT:?PORT is required}"
MODE="${MODE:-tls}"
case "$MODE" in
  tls) : "${TLS_CERT:?TLS_CERT is required for MODE=tls}" "${TLS_KEY:?TLS_KEY is required for MODE=tls}"
       export BIND="${BIND:-0.0.0.0}"
       export OPENSSL_CONF="$DIR/tls/openssl.cnf" ;;
  plain) export BIND="${BIND:-127.0.0.1}" ;;
  *) echo "MODE must be tls or plain" >&2; exit 2 ;;
esac
export PORT R28_MODE="$MODE"
# Rails' generated Dockerfile: production environment, frozen deployment bundle, jemalloc preloaded.
export RAILS_ENV=production RACK_ENV=production
export BUNDLE_GEMFILE="$DIR/app/Gemfile" BUNDLE_APP_CONFIG="$DIR/app/.bundle"
export LD_PRELOAD="$DIR/lib/libjemalloc.so.2"
export SECRET_KEY_BASE="${SECRET_KEY_BASE:-$(od -An -tx1 -N64 /dev/urandom | tr -d ' \n')}"
export PATH="$DIR/ruby/bin:$PATH"
cd "$DIR/app"
# `bundle exec` loads Puma's Ruby executable in this same process (no further exec or fork).
exec "$DIR/ruby/bin/ruby" "$DIR/ruby/bin/bundle" exec puma --config config/puma.rb
