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
# COVERAGE_GROUPS_COMMAND names a command that prints one group of spec files
# per line (space-separated); each group is built and run under kcov on its
# own, and kcov merges the results. Grant uses it, since its whole suite is too
# large to compile as one program. COVERAGE_BUILD_FLAGS adds compiler flags
# (space-separated) to every build.
set -euo pipefail

out="${COVERAGE_DIR:-coverage}"
rm -rf "$out"
mkdir -p "$out"

crystal run scripts/coverage_report.cr -- --self-test

list_of_build_flags=()
if [ -n "${COVERAGE_BUILD_FLAGS:-}" ]; then read -r -a list_of_build_flags <<<"$COVERAGE_BUILD_FLAGS"; fi

list_of_groups=()
if [ -n "${COVERAGE_GROUPS_COMMAND:-}" ]; then
  mapfile -t list_of_groups < <(bash -c "$COVERAGE_GROUPS_COMMAND")
  [ "${#list_of_groups[@]}" -gt 0 ] || { echo "coverage: COVERAGE_GROUPS_COMMAND printed no groups" >&2; exit 64; }
elif [ "$#" -gt 0 ]; then
  list_of_groups=("$*")
else
  list_of_groups=("$(find spec -name '*_spec.cr' | LC_ALL=C sort | tr '\n' ' ')")
fi

# Each group is built with debug information and run under kcov into its own
# folder; kcov ends with the spec run's status. Every group runs even after a
# failure, so a failing spec still shows the coverage the suite reached.
spec_status=0
group_number=0
list_of_kcov_folders=()
for group in "${list_of_groups[@]}"; do
  group_number=$((group_number + 1))
  read -r -a list_of_spec_files <<<"$group"
  [ "${#list_of_spec_files[@]}" -gt 0 ] || continue
  binary="$out/specs-$group_number"
  echo "coverage: group $group_number of ${#list_of_groups[@]} (${#list_of_spec_files[@]} spec files)"
  crystal build --debug "${list_of_build_flags[@]}" -o "$binary" "${list_of_spec_files[@]}"
  kcov --include-path="$PWD/src" "$out/kcov-$group_number" "$binary" --no-color || spec_status=$?
  list_of_kcov_folders+=("$out/kcov-$group_number")
  rm -f "$binary"
done

if [ "${#list_of_kcov_folders[@]}" -eq 1 ]; then
  coverage_json="${list_of_kcov_folders[0]}/specs-1/coverage.json"
else
  kcov --merge "$out/kcov-merged" "${list_of_kcov_folders[@]}"
  coverage_json="$out/kcov-merged/kcov-merged/coverage.json"
fi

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
