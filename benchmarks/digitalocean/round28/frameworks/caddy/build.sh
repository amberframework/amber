#!/usr/bin/env bash
# Packages Caddy on the load generator (Ubuntu 24.04 x86_64, root):
#   build.sh OUT_DIR   ->  OUT_DIR/caddy.tar.gz and OUT_DIR/build.json
# Fetches the official release under /opt/r28/caddy/toolchain: the checksums file is checked
# against its pinned sha256, the tarball against its pinned sha256 and against its sha512 line in
# that checksums file (fails closed). Caddy ships as a binary; nothing is compiled.
set -euo pipefail
NAME=caddy
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
ROOT=/opt/r28/$NAME
PINS="$HERE/framework.json"
PIN_TOOL="$HERE/../support/framework_pins.rb"
CADDY_TARBALL=caddy_2.11.9_linux_amd64.tar.gz

rm -rf "$ROOT"
mkdir -p "$ROOT/toolchain" "$ROOT/downloads" "$ROOT/stage/bin"
ruby "$PIN_TOOL" download "$PINS" caddy-checksums "$ROOT/downloads/caddy_checksums.txt"
ruby "$PIN_TOOL" download "$PINS" caddy "$ROOT/downloads/$CADDY_TARBALL"
(cd "$ROOT/downloads" && grep " $CADDY_TARBALL\$" caddy_checksums.txt | sha512sum -c -)
tar -xzf "$ROOT/downloads/$CADDY_TARBALL" -C "$ROOT/toolchain"

COMMAND="tar -xzf $CADDY_TARBALL (official release binary); caddy validate --config Caddyfile --adapter caddyfile"
cp "$ROOT/toolchain/caddy" "$ROOT/stage/bin/caddy"
cp "$ROOT/toolchain/LICENSE" "$ROOT/stage/LICENSE"
cp "$HERE/Caddyfile" "$HERE/run.sh" "$HERE/framework.json" "$ROOT/stage/"
# Validate the committed Caddyfile with placeholder values (a certificate made only for this check).
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$ROOT/validate-key.pem" \
  -out "$ROOT/validate-cert.pem" -days 1 -subj /CN=caddy-validate > /dev/null 2>&1
(cd "$ROOT/stage" && PORT=8443 UPSTREAM_PORT=8080 BIND=127.0.0.1 TLS_CERT="$ROOT/validate-cert.pem" TLS_KEY="$ROOT/validate-key.pem" \
  XDG_DATA_HOME="$ROOT/state" XDG_CONFIG_HOME="$ROOT/state" bin/caddy validate --config Caddyfile --adapter caddyfile)
(cd "$ROOT/stage" && sha256sum bin/caddy > binaries.sha256 && bin/caddy version > caddy-version.txt)
rm -f "$OUT/$NAME.tar.gz"
tar -czf "$OUT/$NAME.tar.gz" -C "$ROOT/stage" .
ruby "$HERE/../support/build_record.rb" "$OUT" "$NAME" "$COMMAND" "caddy=$("$ROOT/stage/bin/caddy" version | cut -d' ' -f1)"
