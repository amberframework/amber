#!/usr/bin/env bash
# Builds "Amber as generated" on the load generator (Ubuntu 24.04 x86_64, root, 4+ vCPU):
#   build.sh OUT_DIR   ->  OUT_DIR/amber-generated.tar.gz and OUT_DIR/build.json
#
# 1. apt: build-essential and ruby at the versions and SHA256 of apt-build.txt (harness/tools.lock.json's).
# 2. crystal-alpha and minecart from pinned Homebrew (install_toolchain.sh, as the harness installs D-new).
# 3. amber_cli at the commit framework.json pins, from its source tarball (sha256 checked), its shards
#    installed with `minecart install --frozen` (each checked against amber_cli's shard.lock).
# 4. `amber new amber_generated --tls --no-deps --skip-agent-setup`: every generated file stays as
#    generated. shard.yml must already pin the Amber commit framework.json names (the release amber_cli
#    writes); the build stops if it does not. app/shard.lock, which records the checksums amber_cli pins,
#    is installed with `minecart install --frozen`.
# 5. drop_in/ adds three files the generated app does not have: the controller with P0 and P1, the P1
#    request schema, and config/bench_routes.cr with Round 27's 1,000 filler routes and P1's route.
#    The build stops if a drop-in file would replace a generated one.
# 6. crystal-alpha build --release --no-debug --mcpu=x86-64-v2, then a tarball with the binary, the
#    generated config/, public/ and db/, run.sh, and the generated settings for the record.
set -euo pipefail
NAME=amber-generated
APP=amber_generated
HERE="$(cd "$(dirname "$0")" && pwd)"
HARNESS="$(cd "$HERE/../../harness" && pwd)"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
ROOT=/opt/r28/$NAME
PINS="$HERE/framework.json"

rm -rf "$ROOT"
mkdir -p "$ROOT/toolchain" "$ROOT/downloads" "$ROOT/apt" "$ROOT/stage/bin" "$ROOT/stage/lib" "$ROOT/work"

# 1. apt pins (apt_pinned.sh reads "pkg=version sha256" lines from GEN/apt-ROLE.txt).
cp "$HERE/apt-build.txt" "$ROOT/apt/apt-amber-generated.txt"
bash "$HARNESS/remote/apt_pinned.sh" install "$ROOT/apt" amber-generated

pin() { ruby -rjson -e 'value = JSON.parse(File.read(ARGV[0])); ARGV[1].split(".").each { |key| value = value.fetch(key) }; puts value' "$PINS" "$1"; }

# 2. crystal-alpha and minecart (Homebrew refuses root; a build user installs them).
id brewbuild >/dev/null 2>&1 || useradd -m -s /bin/bash brewbuild
echo 'brewbuild ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/brewbuild
mkdir -p /home/linuxbrew /home/brewbuild/r28-homebrew
cp "$HARNESS"/remote/homebrew/*.sh "$HERE/install_toolchain.sh" /home/brewbuild/r28-homebrew/
chown -R brewbuild /home/brewbuild /home/linuxbrew
sudo -u brewbuild -H bash /home/brewbuild/r28-homebrew/install_toolchain.sh /home/brewbuild/r28-homebrew \
  "$(pin pins.homebrew.brew_commit)" "$(pin pins.homebrew.core_commit)" "$(pin pins.homebrew.agent_crystal_tap_commit)" \
  "$(pin pins.homebrew.compiler_version)" "$(pin pins.homebrew.amber_cli_tap_url)" "$(pin pins.homebrew.amber_cli_tap_commit)" \
  "$(pin pins.homebrew.minecart_version)" /home/brewbuild/toolchain-install.txt > "$ROOT/toolchain/install.log" 2>&1 ||
  { tail -40 "$ROOT/toolchain/install.log"; exit 1; }
cp /home/brewbuild/toolchain-install.txt "$ROOT/stage/toolchain-install.txt"
BREW_BIN=/home/linuxbrew/.linuxbrew/bin
export PATH="$BREW_BIN:$PATH"
CRYSTAL="$BREW_BIN/crystal-alpha"
"$CRYSTAL" --version
minecart --version

# 3. amber_cli at the pinned commit.
curl -fsSL --retry 3 -o "$ROOT/downloads/amber_cli.tar.gz" "$(pin pins.downloads.amber_cli.url)"
echo "$(pin pins.downloads.amber_cli.sha256)  $ROOT/downloads/amber_cli.tar.gz" | sha256sum -c -
mkdir -p "$ROOT/amber_cli"
tar -xzf "$ROOT/downloads/amber_cli.tar.gz" -C "$ROOT/amber_cli" --strip-components 1
(
  cd "$ROOT/amber_cli"
  export CRYSTAL_CACHE_DIR="$ROOT/crystal-cache/amber_cli" AMBER_CLI_BUILD_COMMIT="$(pin generator.commit)"
  minecart install --frozen --production --skip-ai-docs --skip-postinstall --skip-executables
  "$CRYSTAL" build src/amber_cli.cr -Dwithout_openssl -o "$ROOT/toolchain/amber"
)

# 4. amber new; the generated Amber pin is checked, never changed.
cd "$ROOT/work"
"$ROOT/toolchain/amber" new "$APP" --tls --no-deps --skip-agent-setup
cd "$ROOT/work/$APP"
find . -type f ! -path './.git/*' -print0 | sort -z | xargs -0 sha256sum > "$ROOT/stage/generated-files.sha256"
AMBER_COMMIT="$(pin app.amber_commit)"
ruby -e '
  path, commit = ARGV
  manifest = File.read(path)
  pattern = /^(  amber:\n    github: amberframework\/amber\n    commit: )[0-9a-f]{40}.*$/
  abort "shard.yml has no amberframework/amber dependency pinned by commit" unless manifest.match?(pattern)
  pinned = manifest[pattern, 0][/[0-9a-f]{40}/]
  abort "the generated shard.yml pins Amber #{pinned}, not #{commit} (framework.json app.amber_commit)" unless pinned == commit
' shard.yml "$AMBER_COMMIT"
cp "$HERE/app/shard.lock" shard.lock
grep -q "git.commit.$AMBER_COMMIT" shard.lock
env CRYSTAL_CACHE_DIR="$ROOT/crystal-cache/app" minecart install --frozen --skip-ai-docs --skip-postinstall
cp config/environments/production.yml "$ROOT/stage/generated-production.yml"

# 5. The drop-in files, never over a generated one.
(cd "$HERE/drop_in" && find . -type f) | while read -r relative; do
  if [ -e "$relative" ]; then
    echo "drop_in/$relative would replace a generated file" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$relative")"
  cp "$HERE/drop_in/$relative" "$relative"
done

# 6. Release build and the tarball.
COMMAND="crystal-alpha build src/$APP.cr --release --no-debug --mcpu=x86-64-v2 -o bin/$APP"
env CRYSTAL_CACHE_DIR="$ROOT/crystal-cache/app" "$CRYSTAL" build "src/$APP.cr" --release --no-debug --mcpu=x86-64-v2 -o "$ROOT/stage/bin/$APP"
cp -R config public "$ROOT/stage/"
mkdir -p "$ROOT/stage/db"
ldd "$ROOT/stage/bin/$APP" | awk '$3 ~ /^\// {print $3}' | while read -r library; do
  case "$(basename "$library")" in
    libc.so.*|libm.so.*|libpthread.so.*|libdl.so.*|librt.so.*|ld-linux*|libgcc_s.so.*) ;;
    *) cp -L "$library" "$ROOT/stage/lib/" ;;
  esac
done
ldd "$ROOT/stage/bin/$APP" > "$ROOT/stage/link-ldd.txt"
cp "$HERE/run.sh" "$PINS" "$ROOT/stage/"
(cd "$ROOT/stage" && find bin lib -type f -print0 | sort -z | xargs -0 -r sha256sum > binaries.sha256)
rm -f "$OUT/$NAME.tar.gz"
tar -czf "$OUT/$NAME.tar.gz" -C "$ROOT/stage" .
ruby -rjson -rdigest -rtime -e '
  out, name, command, crystal_version, minecart_version, amber_cli_commit, amber_commit = ARGV
  tarball = File.join(out, "#{name}.tar.gz")
  record = {
    "name" => name,
    "tarball" => File.basename(tarball),
    "tarball_sha256" => Digest::SHA256.file(tarball).hexdigest,
    "tarball_bytes" => File.size(tarball),
    "toolchain" => {"crystal-alpha" => crystal_version, "minecart" => minecart_version},
    "generator" => {"amber_cli_commit" => amber_cli_commit, "command" => "amber new amber_generated --tls --no-deps --skip-agent-setup"},
    "amber_commit" => amber_commit,
    "build_command" => command,
    "built_at" => Time.now.utc.iso8601,
    "build_host" => `uname -srm`.strip,
  }
  File.write(File.join(out, "build.json"), JSON.pretty_generate(record) + "\n")
  puts JSON.pretty_generate(record)
' "$OUT" "$NAME" "$COMMAND" "$("$CRYSTAL" --version | head -1)" "$(minecart --version | head -1)" "$(pin generator.commit)" "$AMBER_COMMIT"
