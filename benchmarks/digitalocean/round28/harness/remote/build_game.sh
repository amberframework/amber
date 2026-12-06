#!/usr/bin/env bash
# AC5. Runs on the builder load generator. Builds the game kit's sample relay (the kit's own
# Amber V2 relay app, TLS 1.3 on Beryl through its tls_listener) and the kit's relay_load
# generator with one chain's compiler, from the trees the laptop unpacked:
#   /opt/amber-bench/kit                          git archive of amber_game_kit at KIT_COMMIT
#   /opt/amber-bench/kit/sample_game/relay/lib/amber   git archive of amber at the commit the
#                                                 relay's shard.lock pins (checked by the driver)
# and writes the link proof for both, as build_server.sh does for the workload server.
#   build_game.sh CHAIN "RELAY_FLAGS..." "GENERATOR_FLAGS..." [LABEL] [RELAY_ENTRY] [BUILD_GENERATOR]
# LABEL (AC11's before/after sessions) builds the tree /opt/amber-bench/kit-LABEL into
# bin/game_relay_LABEL, its proof into results/build/game-LABEL and its static folder into
# relay_public_LABEL; without it the paths are AC5's (kit, game_relay, game, relay_public).
# RELAY_ENTRY is the relay's main file relative to sample_game/relay (default src/relay.cr);
# BUILD_GENERATOR "no" skips relay_load. relay_load builds from sample_game/relay as
# lib/amber_game_kit/tooling/relay_load/relay_load_main.cr (as its header documents): the kit root
# has no lib/, and relay_load's HTTP/2 transport requires Amber from the relay's lib/.
set -euo pipefail
ROOT=/opt/amber-bench
CHAIN="$1"; RELAY_FLAGS="$2"; GENERATOR_FLAGS="$3"; LABEL="${4:-}"; RELAY_ENTRY="${5:-src/relay.cr}"; BUILD_GENERATOR="${6:-yes}"
CRYSTAL=$ROOT/toolchains/$CHAIN/bin/crystal
if [ -n "$LABEL" ]; then
  OUT=$ROOT/results/build/game-$LABEL; KIT=$ROOT/kit-$LABEL; RELAY=game_relay_$LABEL; PUBLIC=$ROOT/relay_public_$LABEL
else
  OUT=$ROOT/results/build/game; KIT=$ROOT/kit; RELAY=game_relay; PUBLIC=$ROOT/relay_public
fi
mkdir -p $OUT $ROOT/bin
"$CRYSTAL" --version > $OUT/compiler-version.txt
"$CRYSTAL" env > $OUT/compiler-env.txt
if [ -f $ROOT/results/compiler-install-$CHAIN.txt ]; then cp $ROOT/results/compiler-install-$CHAIN.txt $OUT/compiler-install.txt; fi
# The relay's path dependency on the kit, as shards lays it out (lib/amber_game_kit -> ../../..).
ln -sfn ../../.. $KIT/sample_game/relay/lib/amber_game_kit
cd $KIT/sample_game/relay
echo "cd sample_game/relay && $CRYSTAL build $RELAY_ENTRY $RELAY_FLAGS -o $ROOT/bin/$RELAY" > $OUT/relay-build-command.txt
start=$(date +%s)
env CRYSTAL_CACHE_DIR=/tmp/cc-relay-${LABEL:-game} "$CRYSTAL" build $RELAY_ENTRY $RELAY_FLAGS -o $ROOT/bin/$RELAY > $OUT/relay-build.log 2>&1 || { tail -40 $OUT/relay-build.log; exit 1; }
echo "$(( $(date +%s) - start ))" > $OUT/relay-build-seconds.txt
if [ "$BUILD_GENERATOR" = "yes" ]; then
GENERATOR_ENTRY=lib/amber_game_kit/tooling/relay_load/relay_load_main.cr
echo "cd sample_game/relay && $CRYSTAL build $GENERATOR_ENTRY $GENERATOR_FLAGS -o $ROOT/bin/relay_load" > $OUT/generator-build-command.txt
start=$(date +%s)
env CRYSTAL_CACHE_DIR=/tmp/cc-relay-load "$CRYSTAL" build $GENERATOR_ENTRY $GENERATOR_FLAGS -o $ROOT/bin/relay_load > $OUT/generator-build.log 2>&1 || { tail -40 $OUT/generator-build.log; exit 1; }
echo "$(( $(date +%s) - start ))" > $OUT/generator-build-seconds.txt
fi
# The relay serves its page's static folder from its working directory.
rm -rf $PUBLIC && cp -r $KIT/sample_game/relay/public $PUBLIC
cp $KIT/sample_game/relay/config/environments/production.yml $OUT/kit-production.yml
cd $ROOT/bin
BUILT="$RELAY"; if [ "$BUILD_GENERATOR" = "yes" ]; then BUILT="$RELAY relay_load"; fi
sha256sum $BUILT > $OUT/binaries.sha256
for name in $BUILT; do
  ldd $name > $OUT/$name-link-ldd.txt || true
  nm -D --undefined-only $name > $OUT/$name-link-nm-undefined.txt || true
  readelf -d $name | grep NEEDED > $OUT/$name-link-needed.txt || true
  for family in pcre2_ SSL_ OPENSSL_ EVP_ yaml_ GC_ xml inflate iconv; do
    printf '%s\t%s\n' "$family" "$(grep -c -- "$family" $OUT/$name-link-nm-undefined.txt || true)"
  done > $OUT/$name-link-symbol-families.tsv
done
cat $OUT/binaries.sha256
