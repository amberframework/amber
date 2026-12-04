#!/usr/bin/env bash
# Builds the Rails + Puma (YJIT) framework tarball for Round 28 AC6 (frameworks/INTERFACE.md).
#   build.sh OUT_DIR
# Runs on the load generator (Ubuntu 24.04 x86_64, root, 4+ vCPU). Installs the pinned build
# packages (each checked against the SHA256 in the signed archive index), builds CRuby with YJIT
# from the official tarball (sha256 checked) under /opt/r28/rails-puma/toolchain, installs the
# gems from app/Gemfile.lock in frozen deployment mode (Bundler checks every gem against the
# lockfile's CHECKSUMS section), and writes OUT_DIR/rails-puma.tar.gz (Ruby, the vendored gems,
# jemalloc, the app and run.sh) plus OUT_DIR/build.json. Every check fails closed.
# R28_STAGE=toolchain stops after the toolchain (used while the lockfile is being written).
set -euo pipefail

NAME=rails-puma
OUT_DIR="$(realpath -m "${1:?usage: build.sh OUT_DIR}")"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT=/opt/r28/$NAME
TOOLCHAIN=$ROOT/toolchain
WORK=$ROOT/work
STAGE="${R28_STAGE:-all}"
JOBS="$(nproc)"
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8

fail() { echo "build.sh ($NAME): $*" >&2; exit 1; }
command -v jq >/dev/null || fail "jq (part of the Ubuntu 24.04 image) is required"
PINS="$HERE/framework.json"
pin() { jq -er --arg n "$1" --arg f "$2" '.pins.downloads[$n][$f]' "$PINS"; }

# Installs exactly the pinned build packages: each pin's SHA256 must equal the SHA256 in the signed
# archive index (apt then checks each downloaded .deb against that index), and apt may not add any
# package the pins do not list.
install_pinned_packages() {
  # One apt run at a time when two framework builds share the load generator.
  exec 9> /var/lock/r28-apt.lock
  flock 9
  apt-get -o DPkg::Lock::Timeout=900 update -qq
  local specs=() spec sha got
  while read -r spec sha; do
    got="$(apt-cache show "$spec" 2>/dev/null | awk '/^SHA256:/ && !f {print $2; f = 1}')"
    [ "$got" = "$sha" ] || fail "apt pin mismatch: $spec index=${got:-missing} pin=$sha"
    specs+=("$spec")
  done < <(jq -r '.pins.apt.build[] | "\(.spec) \(.sha256)"' "$PINS")
  local extra
  extra="$(apt-get install -s --no-install-recommends --allow-downgrades "${specs[@]}" |
    awk '/^Inst / {v = ($3 ~ /^\[/) ? $4 : $3; gsub(/[()]/, "", v); print $2 "=" v}' |
    grep -vxF -f <(printf '%s\n' "${specs[@]}") || true)"
  [ -z "$extra" ] || fail "apt would install packages the pins do not list: $extra"
  apt-get -o DPkg::Lock::Timeout=900 install -y -qq --no-install-recommends --allow-downgrades "${specs[@]}" >/dev/null
  echo "apt: ${#specs[@]} pinned packages verified and installed"
  exec 9>&-
}

# Downloads one pinned file and checks its sha256; removes it and fails on a mismatch.
fetch_pinned() {
  local name="$1" dest="$2" url want got
  url="$(pin "$name" url)"; want="$(pin "$name" sha256)"
  curl -fsSL --retry 3 -o "$dest" "$url"
  got="$(sha256sum "$dest" | cut -d' ' -f1)"
  [ "$got" = "$want" ] || { rm -f "$dest"; fail "sha256 mismatch for $name: got $got want $want"; }
  echo "verified $name $got"
}

build_ruby() {
  local version; version="$(pin ruby version)"
  rm -rf "$TOOLCHAIN" "$WORK"; mkdir -p "$TOOLCHAIN" "$WORK"
  fetch_pinned ruby "$WORK/ruby.tar.xz"
  tar -xJf "$WORK/ruby.tar.xz" -C "$WORK"
  cd "$WORK/ruby-$version"
  # --enable-load-relative: the tarball runs Ruby from wherever it is unpacked.
  # --enable-yjit: fail the build rather than silently produce a Ruby without YJIT.
  ./configure --prefix="$TOOLCHAIN/ruby" --enable-load-relative --enable-yjit --disable-install-doc \
    > "$WORK/ruby-configure.log"
  make -j"$JOBS" > "$WORK/ruby-make.log" 2>&1 || { tail -40 "$WORK/ruby-make.log" >&2; fail "ruby make failed"; }
  make install > "$WORK/ruby-install.log" 2>&1 || { tail -40 "$WORK/ruby-install.log" >&2; fail "ruby make install failed"; }
  "$TOOLCHAIN/ruby/bin/ruby" -e 'abort "YJIT missing" unless defined?(RubyVM::YJIT); puts "ruby #{RUBY_VERSION} YJIT built in"'
}

started_at="$(date -u +%FT%TZ)"
install_pinned_packages
# R28_REUSE_TOOLCHAIN=1 (development only) keeps a toolchain an earlier run built from the same pins.
if [ "${R28_REUSE_TOOLCHAIN:-0}" = 1 ] && [ -x "$TOOLCHAIN/ruby/bin/ruby" ]; then echo "reusing $TOOLCHAIN/ruby/bin/ruby"; else build_ruby; fi
[ "$STAGE" = toolchain ] && { echo "toolchain stage done: $TOOLCHAIN/ruby"; exit 0; }

PKG="$WORK/pkg/$NAME"
rm -rf "$WORK/pkg"; mkdir -p "$PKG/lib" "$OUT_DIR"
cp -a "$TOOLCHAIN/ruby" "$PKG/ruby"
cp -a "$HERE/app" "$PKG/app"
rm -rf "$PKG/app/.bundle" "$PKG/app/vendor/bundle" "$PKG/app/log" "$PKG/app/tmp"
cp -a "$HERE/run.sh" "$HERE/framework.json" "$HERE/tls" "$PKG/"
# Rails' generated Dockerfile preloads jemalloc (libjemalloc2) to cut memory growth from glibc
# malloc arenas; the target image has no jemalloc, so the pinned package's library ships here.
cp /usr/lib/x86_64-linux-gnu/libjemalloc.so.2 "$PKG/lib/"

grep -q '^CHECKSUMS$' "$PKG/app/Gemfile.lock" || fail "Gemfile.lock has no CHECKSUMS section"
locked_gems="$(awk '/^GEM$/,/^$/' "$PKG/app/Gemfile.lock" | grep -cE '^    [a-z0-9_.-]+ \(')"
checksummed="$(awk '/^CHECKSUMS$/,/^$/' "$PKG/app/Gemfile.lock" | grep -c 'sha256=')"
[ "$checksummed" -ge "$locked_gems" ] || fail "CHECKSUMS lists $checksummed gems with sha256, lockfile has $locked_gems"

export PATH="$PKG/ruby/bin:$PATH"
cd "$PKG/app"
# Rails' Dockerfile: BUNDLE_DEPLOYMENT=1, BUNDLE_WITHOUT=development (test too here). Deployment
# mode is frozen: the lockfile must match the Gemfile exactly and is never rewritten.
bundle config set --local deployment true
bundle config set --local frozen true
bundle config set --local path vendor/bundle
bundle config set --local without "development:test"
bundle install --jobs "$JOBS" > "$WORK/bundle-install.log" 2>&1 || { tail -40 "$WORK/bundle-install.log" >&2; fail "bundle install failed"; }
rm -rf vendor/bundle/ruby/*/cache
RAILS_ENV=production SECRET_KEY_BASE_DUMMY=1 ruby bin/rails runner \
  'abort "eager load failed" unless Rails.application.config.eager_load; puts "routes: #{Rails.application.routes.routes.size}"'
rm -rf log tmp

cd "$WORK/pkg"
# Flat layout, as the other AC6 frameworks: run.sh sits at the top of the unpacked directory.
tar -czf "$OUT_DIR/$NAME.tar.gz" -C "$PKG" .
sha="$(sha256sum "$OUT_DIR/$NAME.tar.gz" | cut -d' ' -f1)"
jq -n --arg name "$NAME" --arg sha "$sha" --arg started "$started_at" --arg finished "$(date -u +%FT%TZ)" \
  --arg ruby "$("$PKG/ruby/bin/ruby" -v)" --arg bundler "$("$PKG/ruby/bin/bundle" -v)" \
  --arg rails "$(cd "$PKG/app" && bundle exec rails -v)" --arg puma "$(cd "$PKG/app" && bundle exec puma --version)" \
  --arg cc "$(gcc --version | head -1)" --arg rustc "$(rustc --version)" \
  --arg host "$(uname -srm) $(. /etc/os-release && echo "$PRETTY_NAME")" \
  --arg commit "$(git -C "$HERE" rev-parse HEAD 2>/dev/null || echo unknown)" \
  '{name: $name, tarball: ($name + ".tar.gz"), tarball_sha256: $sha, started_at: $started, finished_at: $finished,
    source_commit: $commit, build_host: $host,
    toolchain: {ruby: $ruby, bundler: $bundler, rails: $rails, puma: $puma, cc: $cc, rustc: $rustc},
    build_command: "frameworks/rails-puma/build.sh OUT_DIR"}' > "$OUT_DIR/build.json"
echo "built $OUT_DIR/$NAME.tar.gz sha256=$sha"
