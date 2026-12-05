#!/usr/bin/env bash
# Runs on the builder load generator. Builds one labeled workload server (plus its frame-pointer
# profiling build) from /opt/amber-bench/src-LABEL with its own chain's compiler and flags, and
# writes the link proof. The PRIMARY build (yes) also builds the calibration responder and the
# idle-connection holder with the D-old compiler, emits the request payloads, and makes the
# session's self-signed TLS certificate.
#   build_server.sh CHAIN "FLAGS..." LABEL PRIMARY(yes|no) CODEC(yes|no)
set -euo pipefail
ROOT=/opt/amber-bench
CHAIN="$1"; FLAGS="$2"; LABEL="$3"; PRIMARY="${4:-no}"; CODEC="${5:-yes}"
CRYSTAL=$ROOT/toolchains/$CHAIN/bin/crystal
OUT=$ROOT/results/build/$LABEL
BIN=schema_contract_http_server-$LABEL
mkdir -p $OUT $ROOT/bin
cd $ROOT/src-$LABEL
"$CRYSTAL" --version > $OUT/compiler-version.txt
"$CRYSTAL" env > $OUT/compiler-env.txt
if [ -f $ROOT/results/compiler-install-$CHAIN.txt ]; then cp $ROOT/results/compiler-install-$CHAIN.txt $OUT/compiler-install.txt; fi
echo "$CRYSTAL build benchmarks/schema_contract_http_server.cr $FLAGS -o $ROOT/bin/$BIN" > $OUT/build-command.txt
start=$(date +%s)
env CRYSTAL_CACHE_DIR=/tmp/cc-$LABEL "$CRYSTAL" build benchmarks/schema_contract_http_server.cr $FLAGS -o $ROOT/bin/$BIN > $OUT/build.log 2>&1
echo "$(( $(date +%s) - start ))" > $OUT/build-seconds.txt
# A second build with frame pointers, used only by the profiling runs, so perf can walk
# stacks cheaply; measured runs use the binary above, unchanged.
env CRYSTAL_CACHE_DIR=/tmp/cc-$LABEL-profile "$CRYSTAL" build benchmarks/schema_contract_http_server.cr $FLAGS --frame-pointers always -o $ROOT/bin/$BIN-profile > $OUT/profile-build.log 2>&1
names="$BIN $BIN-profile"
# AC4: the codec benchmark, built with this chain's compiler and flags, when the tree has it and
# the cells file runs it (CODEC=yes; round28.rb passes no unless the plan sets codec_runs).
if [ "$CODEC" = "yes" ] && [ -f benchmarks/codec/cbor_json_codec_bench.cr ]; then
  echo "$CRYSTAL build benchmarks/codec/cbor_json_codec_bench.cr $FLAGS -o $ROOT/bin/codec_bench-$LABEL" > $OUT/codec-build-command.txt
  env CRYSTAL_CACHE_DIR=/tmp/cc-$LABEL-codec "$CRYSTAL" build benchmarks/codec/cbor_json_codec_bench.cr $FLAGS -o $ROOT/bin/codec_bench-$LABEL > $OUT/codec-build.log 2>&1
  names="$names codec_bench-$LABEL"
fi
if [ "$PRIMARY" = "yes" ]; then
  TOOLS_CRYSTAL=$ROOT/toolchains/D-old/bin/crystal
  env CRYSTAL_CACHE_DIR=/tmp/cc-cal "$TOOLS_CRYSTAL" build $ROOT/harness/calibration_responder.cr --release -o $ROOT/bin/calibration_responder > $OUT/calibration-build.log 2>&1
  env CRYSTAL_CACHE_DIR=/tmp/cc-holder "$TOOLS_CRYSTAL" build $ROOT/harness/hold_idle_connections.cr --release -o $ROOT/bin/hold_idle_connections > $OUT/holder-build.log 2>&1
  names="$names calibration_responder hold_idle_connections"
fi
cd $ROOT/bin
sha256sum $names > $OUT/binaries.sha256
ldd $BIN > $OUT/link-ldd.txt
nm -D --undefined-only $BIN > $OUT/link-nm-undefined.txt
readelf -d $BIN | grep NEEDED > $OUT/link-needed.txt
# Full dynamic section (RPATH/RUNPATH included) and a count of undefined symbols per C library
# family, so the link proof shows exactly which chain each binary carries.
readelf -W -d -l $BIN > $OUT/link-readelf.txt
for family in pcre2_ SSL_ OPENSSL_ EVP_ yaml_ GC_ xml inflate iconv; do
  printf '%s\t%s\n' "$family" "$(grep -c -- "$family" $OUT/link-nm-undefined.txt || true)"
done > $OUT/link-symbol-families.tsv
if [ "$PRIMARY" = "yes" ]; then
  timeout 5 ./$BIN --port=0 --emit-payloads=$ROOT/payloads > /dev/null 2>&1 || true
  sha256sum $ROOT/payloads/* > $OUT/payload-sha256.txt
  # One ECDSA P-256 certificate per session (what Let's Encrypt issues by default), for every
  # TLS cell on every target. Self-signed: the clients skip verification, which the server
  # never sees, so it changes nothing on the measured side.
  mkdir -p $ROOT/tls
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout $ROOT/tls/key.pem \
    -out $ROOT/tls/cert.pem -days 3 -subj /CN=amber-bench > /dev/null 2>&1
  { openssl x509 -in $ROOT/tls/cert.pem -noout -text; sha256sum $ROOT/tls/cert.pem; } > $OUT/tls-certificate.txt
fi
cat $OUT/binaries.sha256
