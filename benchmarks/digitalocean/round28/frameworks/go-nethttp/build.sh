#!/usr/bin/env bash
# Builds go-nethttp on the load generator (Ubuntu 24.04 x86_64, root):
#   build.sh OUT_DIR   ->  OUT_DIR/go-nethttp.tar.gz and OUT_DIR/build.json
# Installs the pinned Go toolchain under /opt/r28/go-nethttp/toolchain (sha256 checked, fails
# closed), then builds the standard-library-only server from a clean cache. No modules are
# downloaded: the server imports the standard library only, so there is no go.sum.
set -euo pipefail
NAME=go-nethttp
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
ROOT=/opt/r28/$NAME
PINS="$HERE/framework.json"
PIN_TOOL="$HERE/../support/framework_pins.rb"

rm -rf "$ROOT"
mkdir -p "$ROOT/toolchain" "$ROOT/downloads" "$ROOT/stage"
ruby "$PIN_TOOL" download "$PINS" go "$ROOT/downloads/go.linux-amd64.tar.gz"
tar -xzf "$ROOT/downloads/go.linux-amd64.tar.gz" -C "$ROOT/toolchain" --strip-components 1

export GOROOT="$ROOT/toolchain" GOPATH="$ROOT/gopath" GOCACHE="$ROOT/gocache" GOMODCACHE="$ROOT/gopath/pkg/mod"
export GOTOOLCHAIN=local GOFLAGS=-mod=readonly GOPROXY=off CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v1
GO="$ROOT/toolchain/bin/go"
COMMAND="CGO_ENABLED=0 go build -trimpath -o bin/go-nethttp ."
cd "$HERE"
"$GO" version
"$GO" build -trimpath -o "$ROOT/stage/bin/go-nethttp" .

cp "$HERE/run.sh" "$HERE/framework.json" "$ROOT/stage/"
"$GO" version -m "$ROOT/stage/bin/go-nethttp" > "$ROOT/stage/build-info.txt"
rm -f "$OUT/$NAME.tar.gz"
tar -czf "$OUT/$NAME.tar.gz" -C "$ROOT/stage" .
ruby "$HERE/../support/build_record.rb" "$OUT" "$NAME" "$COMMAND" "go=$("$GO" env GOVERSION)"
