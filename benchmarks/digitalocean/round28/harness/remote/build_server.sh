#!/usr/bin/env bash
# Runs on the builder load generator. Builds the workload server and the calibration responder
# from the pushed source tree and writes the link proof. Usage: build_server.sh CHAIN "FLAGS..."
set -euo pipefail
ROOT=/opt/amber-bench
CHAIN="$1"; FLAGS="$2"
CRYSTAL=$ROOT/toolchains/$CHAIN/bin/crystal
OUT=$ROOT/results/build
mkdir -p $OUT
cd $ROOT/src
"$CRYSTAL" --version > $OUT/compiler-version.txt
"$CRYSTAL" env > $OUT/compiler-env.txt
echo "$CRYSTAL build benchmarks/schema_contract_http_server.cr $FLAGS -o $ROOT/bin/schema_contract_http_server" > $OUT/build-command.txt
start=$(date +%s)
env CRYSTAL_CACHE_DIR=/tmp/cc-server "$CRYSTAL" build benchmarks/schema_contract_http_server.cr $FLAGS -o $ROOT/bin/schema_contract_http_server > $OUT/build.log 2>&1
echo "$(( $(date +%s) - start ))" > $OUT/build-seconds.txt
# A second build with frame pointers, used only by the profiling runs, so perf can walk
# stacks cheaply; measured runs use the binary above, unchanged.
env CRYSTAL_CACHE_DIR=/tmp/cc-profile "$CRYSTAL" build benchmarks/schema_contract_http_server.cr $FLAGS --frame-pointers always -o $ROOT/bin/schema_contract_http_server_profile > $OUT/profile-build.log 2>&1
env CRYSTAL_CACHE_DIR=/tmp/cc-cal "$CRYSTAL" build $ROOT/harness/calibration_responder.cr --release -o $ROOT/bin/calibration_responder > $OUT/calibration-build.log 2>&1
cd $ROOT/bin
sha256sum schema_contract_http_server schema_contract_http_server_profile calibration_responder > $OUT/binaries.sha256
ldd schema_contract_http_server > $OUT/link-ldd.txt
nm -D --undefined-only schema_contract_http_server > $OUT/link-nm-undefined.txt
readelf -d schema_contract_http_server | grep NEEDED > $OUT/link-needed.txt
timeout 5 ./schema_contract_http_server --port=0 --emit-payloads=$ROOT/payloads > /dev/null 2>&1 || true
sha256sum $ROOT/payloads/* > $OUT/payload-sha256.txt
cat $OUT/binaries.sha256
