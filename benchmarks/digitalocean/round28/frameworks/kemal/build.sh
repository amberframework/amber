#!/usr/bin/env bash
# Builds kemal on the load generator (Ubuntu 24.04 x86_64, root):
#   build.sh OUT_DIR   ->  OUT_DIR/kemal.tar.gz and OUT_DIR/build.json
# Installs the apt build packages at their pinned versions (index SHA256 and .deb sha256 checked),
# stock Crystal 1.22.3 under /opt/r28/kemal/toolchain (the tarball harness/tools.lock.json pins,
# sha256 checked), and each shard shard.lock names from its GitHub archive at the locked commit
# (sha256 checked, and its version and commit checked against shard.lock). Then a release build.
# The tarball carries the binary and the non-glibc shared libraries it links (OpenSSL, PCRE2,
# zlib), so the target runs exactly what was built here.
set -euo pipefail
NAME=kemal
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
ROOT=/opt/r28/$NAME
PINS="$HERE/framework.json"
PIN_TOOL="$HERE/../support/framework_pins.rb"

ruby "$PIN_TOOL" apt "$PINS"
rm -rf "$ROOT"
mkdir -p "$ROOT/toolchain" "$ROOT/downloads" "$ROOT/src/lib" "$ROOT/stage/bin" "$ROOT/stage/lib"
ruby "$PIN_TOOL" download "$PINS" crystal "$ROOT/downloads/crystal.tar.gz"
tar -xzf "$ROOT/downloads/crystal.tar.gz" -C "$ROOT/toolchain" --strip-components 1

# The shards shard.lock names, each from its pinned archive; shard.lock and the pins must agree.
cp -R "$HERE/shard.yml" "$HERE/shard.lock" "$HERE/src" "$ROOT/src/"
ruby -ryaml -rjson -e '
  lock = YAML.safe_load(File.read(ARGV[0])).fetch("shards")
  pins = JSON.parse(File.read(ARGV[1])).fetch("pins").fetch("downloads")
  shard_pins = pins.select { |key, _| key.start_with?("shard-") }
  abort "shard.lock and framework.json name different shards" unless lock.keys.sort == shard_pins.keys.map { |key| key.delete_prefix("shard-") }.sort
  lock.each do |shard, entry|
    pin = pins.fetch("shard-#{shard}")
    abort "#{shard}: shard.lock #{entry["version"]} but pin #{pin["version"]}" unless entry["version"] == pin["version"]
    abort "#{shard}: pin url is not the locked repository at its commit" unless pin["url"].include?(pin["commit"]) && entry["git"].include?(pin["url"].split("/")[3, 2].join("/"))
  end
  puts lock.keys.join(" ")
' "$HERE/shard.lock" "$PINS" > "$ROOT/shards.txt"
for shard in $(cat "$ROOT/shards.txt"); do
  ruby "$PIN_TOOL" download "$PINS" "shard-$shard" "$ROOT/downloads/shard-$shard.tar.gz"
  mkdir -p "$ROOT/src/lib/$shard"
  tar -xzf "$ROOT/downloads/shard-$shard.tar.gz" -C "$ROOT/src/lib/$shard" --strip-components 1
done

CRYSTAL="$ROOT/toolchain/bin/crystal"
export PATH="$ROOT/toolchain/bin:$PATH" # exception_page runs `shards version` at compile time
COMMAND="KEMAL_ENV=production crystal build --release --no-debug src/kemal_server.cr -o bin/kemal_server"
cd "$ROOT/src"
"$CRYSTAL" --version
env KEMAL_ENV=production CRYSTAL_CACHE_DIR="$ROOT/crystal-cache" "$CRYSTAL" build --release --no-debug src/kemal_server.cr -o "$ROOT/stage/bin/kemal_server"

# Bundle every shared library the binary links except the C library family.
ldd "$ROOT/stage/bin/kemal_server" | awk '$3 ~ /^\// {print $3}' | while read -r library; do
  case "$(basename "$library")" in
    libc.so.*|libm.so.*|libpthread.so.*|libdl.so.*|librt.so.*|ld-linux*|libgcc_s.so.*) ;;
    *) cp -L "$library" "$ROOT/stage/lib/" ;;
  esac
done
ldd "$ROOT/stage/bin/kemal_server" > "$ROOT/stage/link-ldd.txt"
(cd "$ROOT/stage" && sha256sum bin/* lib/* > binaries.sha256)
cp "$HERE/run.sh" "$HERE/framework.json" "$ROOT/stage/"
rm -f "$OUT/$NAME.tar.gz"
tar -czf "$OUT/$NAME.tar.gz" -C "$ROOT/stage" .
ruby "$HERE/../support/build_record.rb" "$OUT" "$NAME" "$COMMAND" \
  "crystal=$("$CRYSTAL" --version | head -1)" "llvm=$("$CRYSTAL" --version | awk '/LLVM/ {print $2}')" \
  "kemal=$(ruby -ryaml -e 'puts YAML.safe_load(File.read(ARGV[0]))["shards"]["kemal"]["version"]' "$HERE/shard.lock")" \
  "openssl=$(ls "$ROOT/stage/lib" | grep -E '^libssl' || true)"
