#!/usr/bin/env bash
# Exercise the same wait4 guard and trial command as the hosted measurements.
set -euo pipefail
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
measure="$RUNNER_TEMP/measure"
expect() {
  local expected=$1 message=$2 result=0
  shift 2
  "$@" > "$dir/output" 2>&1 || result=$?
  if [[ $result != "$expected" ]] || ! grep -Fq "$message" "$dir/output"; then
    cat "$dir/output"
    echo "expected $expected $message, got $result" >&2
    exit 1
  fi
}
expect 2 'usage: measure COMMAND [ARGS...]' "$measure"
expect 0 'Peak process RSS in KiB:' "$measure" sh -c 'exit 0'
expect 42 'Peak process RSS in KiB:' "$measure" sh -c 'exit 42'

# Include the real check in a separate driver with known kernel readings.
cc -Wall -Werror -Iscripts -x c -o "$dir/peak" - <<'C'
#include <stdlib.h>
#define main measure_main
#include "measure_compiler.c"
#undef main
int main(int argc, char **argv) {
  return check_peak(strtol(argv[1], NULL, 10));
}
C
"$dir/peak" 1
"$dir/peak" 3906249
expect 1 'Peak RSS must be positive and below 4 GB' "$dir/peak" 0
expect 1 'Peak RSS must be positive and below 4 GB' "$dir/peak" 3906250

# Synthetic memory and JUnit inputs exercise the actual shell comparisons.
cat > "$dir/fixture" <<'SH'
awk() { echo "$SAMPLE"; }
timeout() {
  test "$1" = 840 || exit 90
  sleep 0.25
  for ((i=0;i<TOTAL;i++)); do echo "<testcase name=\"fixture-$i\"/>"; done > "$REPORT.xml"
  return "$STATUS"
}
source scripts/compiler_trial.sh "$REPORT"
SH
export REPORT="$dir/report" STATUS=0 TOTAL=13 SAMPLE=1 MODE=plain
expect 0 'anonymous bytes: 1' bash "$dir/fixture"
MODE=incremental SAMPLE=3999999999 expect 0 'anonymous bytes: 3999999999' bash "$dir/fixture"
MODE='' expect 2 'unknown trial mode' bash "$dir/fixture"
MODE=other expect 2 'unknown trial mode' bash "$dir/fixture"
SAMPLE=0 expect 1 'Build memory measurement missing' bash "$dir/fixture"
SAMPLE=4000000000 expect 1 'Build memory must be measured under 4 GB' bash "$dir/fixture"
STATUS=42 expect 42 'anonymous bytes: 1' bash "$dir/fixture"
for count in 12 14; do
  TOTAL=$count expect 1 'Expected 13 slot examples' bash "$dir/fixture"
done
echo 'Trial memory, modes, compiler status and example counts passed'
