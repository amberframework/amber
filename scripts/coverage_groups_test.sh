#!/usr/bin/env bash
# Tests scripts/coverage_groups.sh at its edges in scratch folders: no spec
# file, one, exactly one per group, one more than the groups, and files that
# are not specs. The coverage job runs it before each measurement.
#
#   scripts/coverage_groups_test.sh
set -euo pipefail

groups_script="$(cd "$(dirname "$0")" && pwd)/coverage_groups.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
passed=0 failed=0

# Makes a fresh folder holding the given files and prints its path.
folder_with() {
  local folder
  folder="$(mktemp -d "$scratch/case.XXXXXX")"
  for file in "$@"; do
    mkdir -p "$folder/$(dirname "$file")"
    : > "$folder/$file"
  done
  echo "$folder"
}

# expect NAME STATUS EXPECTED_OUTPUT FILE...: runs the script among FILE...
# and compares its exit status and its whole output (stdout and stderr).
expect() {
  local name="$1" wanted_status="$2" wanted_output="$3"
  shift 3
  local folder status=0 output
  folder="$(folder_with "$@")"
  output="$(cd "$folder" && "$groups_script" 2>&1)" || status=$?
  if [ "$status" = "$wanted_status" ] && [ "$output" = "$wanted_output" ]; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf 'coverage_groups_test failed: %s: exit %s, wanted %s\n--- output\n%s\n--- wanted\n%s\n' \
      "$name" "$status" "$wanted_status" "$output" "$wanted_output" >&2
  fi
}

expect "no spec folder fails" 66 "coverage_groups: no spec files under spec/"
expect "an empty spec folder fails" 66 "coverage_groups: no spec files under spec/" spec/.keep
expect "files that are not specs count as none" 66 "coverage_groups: no spec files under spec/" \
  spec/spec_helper.cr spec/support/helper.cr
expect "one spec file makes one group" 0 "spec/a_spec.cr" spec/a_spec.cr
expect "four spec files make four groups of one" 0 "$(printf '%s\n' spec/a_spec.cr spec/b_spec.cr spec/c_spec.cr spec/d_spec.cr)" \
  spec/d_spec.cr spec/c_spec.cr spec/b_spec.cr spec/a_spec.cr
expect "five spec files make four sorted groups, the last holding two" 0 \
  "$(printf '%s\n' spec/a_spec.cr spec/b/c_spec.cr spec/b_spec.cr "spec/d_spec.cr spec/e_spec.cr")" \
  spec/e_spec.cr spec/d_spec.cr spec/b_spec.cr spec/b/c_spec.cr spec/a_spec.cr spec/spec_helper.cr

echo "coverage_groups_test: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
