#!/usr/bin/env bash
# Builds the Phoenix + Bandit framework tarball for Round 28 AC6 (frameworks/INTERFACE.md).
#   build.sh OUT_DIR
# Runs on the load generator (Ubuntu 24.04 x86_64, root, 4+ vCPU). Installs the pinned build
# packages (each checked against the SHA256 in the signed archive index), builds Erlang/OTP from
# the official source tarball, installs the official precompiled Elixir, Hex and rebar3 (every
# download sha256 checked) under /opt/r28/phoenix-bandit/toolchain, fetches the hex packages
# from app/mix.lock (Hex checks each tarball against its lock checksum; --check-locked refuses
# any lock change), and writes OUT_DIR/phoenix-bandit.tar.gz (a `mix release` that includes
# ERTS, plus run.sh) and OUT_DIR/build.json. Every check fails closed.
# R28_STAGE=toolchain stops after the toolchain (used while the lockfile is being written).
set -euo pipefail

NAME=phoenix-bandit
OUT_DIR="$(realpath -m "${1:?usage: build.sh OUT_DIR}")"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT=/opt/r28/$NAME
TOOLCHAIN=$ROOT/toolchain
WORK=$ROOT/work
STAGE="${R28_STAGE:-all}"
JOBS="$(nproc)"
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 LANG=C.UTF-8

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

build_toolchain() {
  local otp_version; otp_version="$(pin otp version)"
  rm -rf "$TOOLCHAIN" "$WORK"; mkdir -p "$TOOLCHAIN" "$WORK"
  fetch_pinned otp "$WORK/otp.tar.gz"
  fetch_pinned elixir "$WORK/elixir.zip"
  fetch_pinned hex "$WORK/hex-$(pin hex version).ez"  # mix names the archive after its file
  fetch_pinned rebar3 "$WORK/rebar3"
  tar -xzf "$WORK/otp.tar.gz" -C "$WORK"
  cd "$WORK/otp_src_$otp_version"
  # The release copies ERTS into the tarball, so the target needs no Erlang install. OpenSSL's
  # libcrypto is linked statically into the crypto NIF so the target's libssl version does not
  # matter; applications a web server never loads are left out.
  ./configure --prefix="$TOOLCHAIN/otp" --with-ssl --disable-dynamic-ssl-lib --without-javac \
    --without-wx --without-odbc --without-jinterface --without-debugger --without-observer \
    --without-et --without-megaco > "$WORK/otp-configure.log" 2>&1 ||
    { tail -40 "$WORK/otp-configure.log" >&2; fail "otp configure failed"; }
  make -j"$JOBS" > "$WORK/otp-make.log" 2>&1 || { tail -40 "$WORK/otp-make.log" >&2; fail "otp make failed"; }
  make install > "$WORK/otp-install.log" 2>&1 || { tail -40 "$WORK/otp-install.log" >&2; fail "otp make install failed"; }
  mkdir -p "$TOOLCHAIN/elixir"
  unzip -q "$WORK/elixir.zip" -d "$TOOLCHAIN/elixir"
  install -m 0755 "$WORK/rebar3" "$TOOLCHAIN/rebar3"
  export PATH="$TOOLCHAIN/otp/bin:$TOOLCHAIN/elixir/bin:$PATH"
  erl -noshell -eval 'io:format("OTP ~s, crypto ~s~n", [erlang:system_info(otp_release), element(3, hd(crypto:info_lib()))]), halt().'
  elixir --version | tail -1
}

started_at="$(date -u +%FT%TZ)"
install_pinned_packages
# R28_REUSE_TOOLCHAIN=1 (development only) keeps a toolchain an earlier run built from the same pins.
if [ "${R28_REUSE_TOOLCHAIN:-0}" = 1 ] && [ -x "$TOOLCHAIN/elixir/bin/elixir" ]; then echo "reusing $TOOLCHAIN/elixir/bin/elixir"; else build_toolchain; fi
[ "$STAGE" = toolchain ] && { echo "toolchain stage done: $TOOLCHAIN"; exit 0; }

export PATH="$TOOLCHAIN/otp/bin:$TOOLCHAIN/elixir/bin:$PATH"
export MIX_HOME="$WORK/mix" HEX_HOME="$WORK/hex" MIX_ENV=prod
# Hex and rebar3 come from the pinned downloads above, never from `mix local.hex` over the network.
mix archive.install --force "$WORK/hex-$(pin hex version).ez" > /dev/null
mix local.rebar --force rebar3 "$TOOLCHAIN/rebar3" > /dev/null

APP="$WORK/app"
rm -rf "$APP"; cp -a "$HERE/app" "$APP"
rm -rf "$APP/_build" "$APP/deps"
cd "$APP"
[ -s mix.lock ] || fail "mix.lock missing"
# --check-locked fails if the lock would change; Hex verifies every package tarball against the
# checksum recorded in mix.lock and the registry's signature before unpacking it.
mix deps.get --only prod --check-locked > "$WORK/deps-get.log" 2>&1 || { cat "$WORK/deps-get.log" >&2; fail "mix deps.get failed"; }
mix compile --warnings-as-errors > "$WORK/compile.log" 2>&1 || { tail -40 "$WORK/compile.log" >&2; fail "mix compile failed"; }
mix release --overwrite > "$WORK/release.log" 2>&1 || { tail -40 "$WORK/release.log" >&2; fail "mix release failed"; }

PKG="$WORK/pkg/$NAME"
rm -rf "$WORK/pkg"; mkdir -p "$PKG" "$OUT_DIR"
cp -a "$APP/_build/prod/rel/phoenix_bench" "$PKG/release"
cp "$HERE/run.sh" "$HERE/framework.json" "$PKG/"
ls "$PKG/release" | grep -q '^erts-' || fail "release does not include ERTS"

cd "$WORK/pkg"
# Flat layout, as the other AC6 frameworks: run.sh sits at the top of the unpacked directory.
tar -czf "$OUT_DIR/$NAME.tar.gz" -C "$PKG" .
sha="$(sha256sum "$OUT_DIR/$NAME.tar.gz" | cut -d' ' -f1)"
jq -n --arg name "$NAME" --arg sha "$sha" --arg started "$started_at" --arg finished "$(date -u +%FT%TZ)" \
  --arg otp "$(erl -noshell -eval 'io:format("~s", [erlang:system_info(system_version)]), halt().' | tr -s ' \n' ' ')" \
  --arg elixir "$(elixir --version | tail -1)" --arg hex "$(pin hex version)" --arg rebar3 "$(pin rebar3 version)" \
  --arg deps "$(cd "$APP" && mix deps --all 2>/dev/null | grep '^\*' | sed 's/^\* //' | tr '\n' ';')" \
  --arg cc "$(gcc --version | head -1)" \
  --arg host "$(uname -srm) $(. /etc/os-release && echo "$PRETTY_NAME")" \
  --arg commit "$(git -C "$HERE" rev-parse HEAD 2>/dev/null || echo unknown)" \
  '{name: $name, tarball: ($name + ".tar.gz"), tarball_sha256: $sha, started_at: $started, finished_at: $finished,
    source_commit: $commit, build_host: $host,
    toolchain: {otp: $otp, elixir: $elixir, hex: $hex, rebar3: $rebar3, cc: $cc}, hex_packages: $deps,
    build_command: "frameworks/phoenix-bandit/build.sh OUT_DIR"}' > "$OUT_DIR/build.json"
echo "built $OUT_DIR/$NAME.tar.gz sha256=$sha"
