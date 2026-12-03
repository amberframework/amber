#!/usr/bin/env bash
# Runs on the builder load generator. Builds one labeled workload server (plus its frame-pointer
# profiling build) from /opt/amber-bench/src-LABEL and writes the link proof. The "head" label
# also builds the calibration responder and emits the request payloads.
#   build_server.sh CHAIN "FLAGS..." LABEL
set -euo pipefail
ROOT=/opt/amber-bench
CHAIN="$1"; FLAGS="$2"; LABEL="${3:-head}"
CRYSTAL=$ROOT/toolchains/$CHAIN/bin/crystal
OUT=$ROOT/results/build/$LABEL
BIN=schema_contract_http_server-$LABEL
mkdir -p $OUT $ROOT/bin
cd $ROOT/src-$LABEL
"$CRYSTAL" --version > $OUT/compiler-version.txt
"$CRYSTAL" env > $OUT/compiler-env.txt
echo "$CRYSTAL build benchmarks/schema_contract_http_server.cr $FLAGS -o $ROOT/bin/$BIN" > $OUT/build-command.txt
start=$(date +%s)
env CRYSTAL_CACHE_DIR=/tmp/cc-$LABEL "$CRYSTAL" build benchmarks/schema_contract_http_server.cr $FLAGS -o $ROOT/bin/$BIN > $OUT/build.log 2>&1
echo "$(( $(date +%s) - start ))" > $OUT/build-seconds.txt
# A second build with frame pointers, used only by the profiling runs, so perf can walk
# stacks cheaply; measured runs use the binary above, unchanged.
env CRYSTAL_CACHE_DIR=/tmp/cc-$LABEL-profile "$CRYSTAL" build benchmarks/schema_contract_http_server.cr $FLAGS --frame-pointers always -o $ROOT/bin/$BIN-profile > $OUT/profile-build.log 2>&1
names="$BIN $BIN-profile"
if [ "$LABEL" = "head" ]; then
  env CRYSTAL_CACHE_DIR=/tmp/cc-cal "$CRYSTAL" build $ROOT/harness/calibration_responder.cr --release -o $ROOT/bin/calibration_responder > $OUT/calibration-build.log 2>&1
  names="$names calibration_responder"
fi
cd $ROOT/bin
sha256sum $names > $OUT/binaries.sha256
ldd $BIN > $OUT/link-ldd.txt
nm -D --undefined-only $BIN > $OUT/link-nm-undefined.txt
readelf -d $BIN | grep NEEDED > $OUT/link-needed.txt
if [ "$LABEL" = "head" ]; then
  timeout 5 ./$BIN --port=0 --emit-payloads=$ROOT/payloads > /dev/null 2>&1 || true
  sha256sum $ROOT/payloads/* > $OUT/payload-sha256.txt
fi
cat $OUT/binaries.sha256
