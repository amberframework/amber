#!/usr/bin/env bash
# Measures the line coverage of src/ with kcov: builds the specs with debug
# information, runs them under kcov, and checks the result against the floor
# in .coverage-floor (scripts/coverage_report.cr). The coverage job in CI runs
# it; it needs crystal and kcov on PATH and the shards installed.
#
#   scripts/coverage.sh                 every spec file
#   scripts/coverage.sh SPEC_FILE...    only these (a partial measurement)
#
# COVERAGE_DIR (default: coverage) holds the spec binary and kcov's output.
# COVERAGE_PART="PREFIX FLOOR_FILE" gives the files under PREFIX a floor of
# their own (amber_cli keeps src/amber_lsp/ in .coverage-floor-amber-lsp);
# .coverage-floor then covers the rest of src/.
set -euo pipefail

out="${COVERAGE_DIR:-coverage}"
rm -rf "$out"
mkdir -p "$out"

if [ "$#" -gt 0 ]; then
  list_of_spec_files=("$@")
else
  mapfile -t list_of_spec_files < <(find spec -name '*_spec.cr' | LC_ALL=C sort)
fi

crystal run scripts/coverage_report.cr -- --self-test
crystal build --debug -o "$out/specs" "${list_of_spec_files[@]}"

# kcov ends with the spec run's status; the report runs either way, so a
# failing spec still shows the coverage it reached.
spec_status=0
kcov --include-path="$PWD/src" "$out/kcov" "$out/specs" --no-color || spec_status=$?

coverage_json="$out/kcov/specs/coverage.json"
part_prefix="" part_floor=""
if [ -n "${COVERAGE_PART:-}" ]; then
  read -r part_prefix part_floor <<<"$COVERAGE_PART"
  [ -n "$part_prefix" ] && [ -n "$part_floor" ] \
    || { echo "coverage: COVERAGE_PART is \"PREFIX FLOOR_FILE\"" >&2; exit 64; }
fi

# Prints the report for one scope and returns its status: FLOOR_FILE (checked
# only when it exists), then the scope options for coverage_report.cr.
report_scope() {
  local floor_file="$1"
  shift
  local list_of_floor_arguments=()
  if [ -f "$floor_file" ]; then list_of_floor_arguments=("$floor_file"); fi
  crystal run scripts/coverage_report.cr -- "$coverage_json" "${list_of_floor_arguments[@]}" "$@"
}

report_status=0
if [ -n "$part_prefix" ]; then
  report_scope .coverage-floor --outside "$part_prefix" || report_status=$?
  part_status=0
  report_scope "$part_floor" --within "$part_prefix" || part_status=$?
  if [ "$part_status" -gt "$report_status" ]; then report_status="$part_status"; fi
else
  report_scope .coverage-floor || report_status=$?
fi

if [ "$spec_status" -ne 0 ]; then
  echo "coverage: the specs failed under kcov (status $spec_status)" >&2
  exit "$spec_status"
fi
exit "$report_status"
