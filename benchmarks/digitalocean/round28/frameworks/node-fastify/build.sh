#!/usr/bin/env bash
# Builds node-fastify on the load generator (Ubuntu 24.04 x86_64, root):
#   build.sh OUT_DIR   ->  OUT_DIR/node-fastify.tar.gz and OUT_DIR/build.json
# Installs the pinned Node.js LTS under /opt/r28/node-fastify/toolchain: the SHASUMS256.txt file
# is checked against its pin, the tarball against its pin and against its line in that file
# (fails closed). Then `npm ci` installs exactly package-lock.json, which npm checks against each
# package's sha512 integrity; a lock entry without integrity stops the build.
set -euo pipefail
NAME=node-fastify
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
ROOT=/opt/r28/$NAME
PINS="$HERE/framework.json"
PIN_TOOL="$HERE/../support/framework_pins.rb"
NODE_TARBALL=node-v26.14.0-linux-x64.tar.gz

rm -rf "$ROOT"
mkdir -p "$ROOT/toolchain" "$ROOT/downloads" "$ROOT/stage/runtime/bin"
ruby "$PIN_TOOL" download "$PINS" node-shasums "$ROOT/downloads/SHASUMS256.txt"
ruby "$PIN_TOOL" download "$PINS" node "$ROOT/downloads/$NODE_TARBALL"
(cd "$ROOT/downloads" && grep " $NODE_TARBALL\$" SHASUMS256.txt | sha256sum -c -)
tar -xzf "$ROOT/downloads/$NODE_TARBALL" -C "$ROOT/toolchain" --strip-components 1

ruby -rjson -e '
  lock = JSON.parse(File.read(ARGV[0]))
  missing = lock.fetch("packages").reject { |path, entry| path.empty? || entry["integrity"].to_s.start_with?("sha512-") }
  abort "package-lock.json entries without sha512 integrity: #{missing.keys.join(", ")}" unless missing.empty?
  puts "package-lock.json: #{lock["packages"].size - 1} packages, every one with sha512 integrity"
' "$HERE/package-lock.json"

export PATH="$ROOT/toolchain/bin:$PATH" NODE_ENV=production
export npm_config_cache="$ROOT/npm-cache" npm_config_registry=https://registry.npmjs.org/ npm_config_update_notifier=false
cp "$HERE/package.json" "$HERE/package-lock.json" "$HERE/server.js" "$HERE/run.sh" "$HERE/framework.json" "$ROOT/stage/"
COMMAND="npm ci --omit=dev --ignore-scripts --no-audit --no-fund"
(cd "$ROOT/stage" && $COMMAND)
cp "$ROOT/toolchain/bin/node" "$ROOT/stage/runtime/bin/node"
cp "$ROOT/toolchain/LICENSE" "$ROOT/stage/runtime/LICENSE"
(cd "$ROOT/stage" && runtime/bin/node -e 'console.log(`node ${process.version}, fastify ${require("fastify/package.json").version}`)')
rm -f "$OUT/$NAME.tar.gz"
tar -czf "$OUT/$NAME.tar.gz" -C "$ROOT/stage" .
ruby "$HERE/../support/build_record.rb" "$OUT" "$NAME" "$COMMAND" "node=$(node --version)" "npm=$(npm --version)" \
  "fastify=$(cd "$ROOT/stage" && node -p 'require("fastify/package.json").version')"
