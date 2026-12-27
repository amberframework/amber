#!/usr/bin/env bash
# Measures the line coverage of src/ with kcov: builds the specs with debug
# information, runs them under kcov, and checks the result against the floor
# in .coverage-floor (scripts/coverage_report.cr). The coverage job in CI runs
# it; it needs Crystal and kcov on PATH and the shards installed.
#
#   scripts/coverage.sh                 every spec file
#   scripts/coverage.sh SPEC_FILE...    only these (a partial measurement)
#
#   scripts/coverage.sh --part N       one CI part, floor checked after merge
#
# Settings, all optional:
#   CRYSTAL                       the compiler (default: crystal)
#   COVERAGE_DIR                  the spec binaries and kcov's output, a folder inside
#                                 this one that is emptied first (default: coverage)
#   COVERAGE_PART="PREFIX FILE"   gives the files under PREFIX a floor of their own in
#                                 FILE (amber_cli keeps src/amber_lsp/ in
#                                 .coverage-floor-amber-lsp); .coverage-floor then
#                                 covers the rest of src/
#   COVERAGE_GROUPS_COMMAND       a command that prints one group of spec files per
#                                 line (space-separated); each group is built and run
#                                 under kcov on its own and kcov merges the results,
#                                 for a suite too large to compile as one program
#   COVERAGE_BUILD_FLAGS          extra compiler flags (space-separated) for every build
#   COVERAGE_ALLOW_MISSING_FLOOR  set to 1 to report without a floor file (the first
#                                 measurement); otherwise a missing floor file fails
#
# Exit status: the spec run's status when a spec fails, else 1 below a floor,
# 2 for unusable input, 64 for a wrong setting, 0 at or above every floor.
set -euo pipefail

crystal="${CRYSTAL:-crystal}"
out="${COVERAGE_DIR:-coverage}"

# The settings are checked before any build.
[[ "$out" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)*$ && "$out" != *..* ]] \
  || { echo "coverage: COVERAGE_DIR must be a folder inside this one, such as coverage (it is emptied first)" >&2; exit 64; }
# The entry files live in $out and require each spec relative to it (Crystal
# resolves `require "./x"` and `require "../x"` from the requiring file and
# takes no absolute path), so one "../" per level of $out leads back here.
slashes_in_out="${out//[^\/]/}"
back_to_project="../"
for ((level = 0; level < ${#slashes_in_out}; level++)); do back_to_project+="../"; done
command -v kcov >/dev/null || { echo "coverage: kcov is not on PATH" >&2; exit 64; }
command -v "$crystal" >/dev/null || { echo "coverage: $crystal is not on PATH" >&2; exit 64; }
list_of_build_flags=()
if [ -n "${COVERAGE_BUILD_FLAGS:-}" ]; then read -r -a list_of_build_flags <<<"$COVERAGE_BUILD_FLAGS"; fi
part_prefix="" part_floor="" part_extra=""
if [ -n "${COVERAGE_PART:-}" ]; then
  read -r part_prefix part_floor part_extra <<<"$COVERAGE_PART"
  [ -n "$part_prefix" ] && [ -n "$part_floor" ] && [ -z "$part_extra" ] \
    || { echo "coverage: COVERAGE_PART is \"PREFIX FLOOR_FILE\"" >&2; exit 64; }
fi
list_of_floor_files=(.coverage-floor)
if [ -n "$part_floor" ]; then list_of_floor_files+=("$part_floor"); fi
if [ "${COVERAGE_ALLOW_MISSING_FLOOR:-}" != 1 ]; then
  for floor_file in "${list_of_floor_files[@]}"; do
    [ -f "$floor_file" ] || { echo "coverage: no floor file $floor_file (COVERAGE_ALLOW_MISSING_FLOOR=1 reports without one)" >&2; exit 64; }
  done
fi

# One group per line; blank lines are skipped. A failing groups command fails
# the run, so a partial list never passes for the whole suite.
list_of_groups=()
part_number=""
list_of_filters=()
if [ "${1:-}" = --part ]; then
  selection="$(ruby scripts/coverage_parts.rb "${@:2}")"
  part_number="$2"
  read -r tag files <<<"$selection"
  read -r -a group_files <<<"$files"
  middle=$((${#group_files[@]} / 2))
  list_of_groups=("$files")
  if [ "$middle" -gt 0 ]; then list_of_groups=("${group_files[*]:0:middle}" "${group_files[*]:middle}"); fi
  if [ "$tag" = slot_writers ]; then
    for group in "${list_of_groups[@]}"; do
      if [[ "$group" == *request_slot_leak_fuzz_spec.cr* ]]; then list_of_groups=("$group"); fi
    done
  fi
  if [ "$tag" != - ]; then list_of_filters=(--tag "$tag"); fi
elif [ -n "${COVERAGE_GROUPS_COMMAND:-}" ]; then
  groups_output="$(bash -o pipefail -c "$COVERAGE_GROUPS_COMMAND")" \
    || { echo "coverage: COVERAGE_GROUPS_COMMAND failed" >&2; exit 64; }
  while IFS= read -r line; do
    if [[ "$line" =~ [^[:space:]] ]]; then list_of_groups+=("$line"); fi
  done <<<"$groups_output"
elif [ "$#" -gt 0 ]; then
  list_of_groups=("$*")
else
  every_spec_file="$(find spec -name '*_spec.cr' | LC_ALL=C sort | tr '\n' ' ')"
  if [[ "$every_spec_file" =~ [^[:space:]] ]]; then list_of_groups=("$every_spec_file"); fi
fi
[ "${#list_of_groups[@]}" -gt 0 ] || { echo "coverage: no spec files to measure" >&2; exit 64; }

# Every spec file is checked before anything is deleted or built. Each group
# becomes one entry file of `require` lines, as `crystal spec` builds, so a
# spec that requires another spec file loads it where it asks for it.
list_of_entries=()
list_of_group_sizes=()
for group in "${list_of_groups[@]}"; do
  read -r -a list_of_spec_files <<<"$group"
  [ "${#list_of_spec_files[@]}" -gt 0 ] || { echo "coverage: no spec files to measure" >&2; exit 64; }
  entry_text=""
  for spec_file in "${list_of_spec_files[@]}"; do
    [ -f "$spec_file" ] || { echo "coverage: no spec file $spec_file" >&2; exit 64; }
    spec_file="${spec_file#./}"
    [[ "$spec_file" =~ ^[A-Za-z0-9_][A-Za-z0-9_./-]*\.cr$ && "$spec_file" != *..* ]] \
      || { echo "coverage: refused spec file $spec_file (a path inside this folder: letters, digits, _ . / -)" >&2; exit 64; }
    entry_text+="require \"$back_to_project$spec_file\""$'\n'
  done
  list_of_entries+=("$entry_text")
  list_of_group_sizes+=("${#list_of_spec_files[@]}")
done
source_folder="$(pwd -P)/src"

rm -rf "$out"
mkdir -p "$out"
# An absolute path: kcov preloads a library from its output folder into every
# child process, and children that start in another folder (a spec that runs
# the CLI from a temporary folder) only find it by an absolute path.
out="$(cd "$out" && pwd -P)"
if [ -z "$part_number" ]; then "$crystal" run scripts/coverage_report.cr -- --self-test; fi

# Full debug information keeps method entry lines visible. A fresh runner
# can emit one LLVM module, avoiding a copy of debug types in every module.
build=("$crystal" build --debug)
if [ -n "$part_number" ]; then build+=(--single-module); build=(env GC_FREE_SPACE_DIVISOR=10 GC_MARKERS=1 "${build[@]}"); fi
if [ "${RUNNER_OS:-}" = Linux ]; then
  build=(/usr/bin/time -f 'coverage build: %e s, peak RSS %M KiB' timeout 14m "${build[@]}")
fi

# Each group is built with debug information and run under kcov into its own
# folder; kcov ends with the spec run's status. Every group runs even after a
# failure, so a failing spec still shows the coverage the suite reached.
#
# GC_RETRY_SIGNALS=0: to collect, the garbage collector signals each thread and
# waits for its answer. kcov relays every signal from the same loop that writes
# its report, so an answer can come late. After about 100 ms the collector sends
# the signal again; under a slow kcov its count of answers then stops matching
# the number of threads, and it aborts with "Signals delivery fails constantly"
# (#2378). With 0 it waits instead.
spec_status=0
list_of_kcov_folders=()
for index in "${!list_of_entries[@]}"; do
  group_number=$((index + 1))
  binary="$out/specs-$group_number"
  entry="$binary.cr"
  printf '%s' "${list_of_entries[$index]}" > "$entry"
  echo "coverage: group $group_number of ${#list_of_groups[@]} (${list_of_group_sizes[$index]} spec files)"
  "${build[@]}" ${list_of_build_flags[@]+"${list_of_build_flags[@]}"} -o "$binary" "$entry"
  group_status=0
  GC_RETRY_SIGNALS=0 kcov --include-path="$source_folder" "$out/kcov-$group_number" "$binary" --no-color \
    --junit_output "$out/examples-$group_number.xml" ${list_of_filters[@]+"${list_of_filters[@]}"} || group_status=$?
  if [ "$group_status" -ne 0 ] && [ "$spec_status" -eq 0 ]; then spec_status="$group_status"; fi
  list_of_kcov_folders+=("$out/kcov-$group_number")
  rm -f "$binary"
done

if [ -n "$part_number" ]; then
  if [ "$spec_status" -ne 0 ]; then
    echo "coverage: part $part_number failed (status $spec_status)" >&2
    exit "$spec_status"
  fi
  if [ "${#list_of_kcov_folders[@]}" -gt 1 ]; then
    kcov --merge "$out/kcov-merged" "${list_of_kcov_folders[@]}"
    cp "$out/kcov-merged/kcov-merged/cobertura.xml" "$out/cobertura.xml"
  else
    cp "$out/kcov-1/specs-1/cobertura.xml" "$out/cobertura.xml"
  fi
  exit 0
fi

if [ "${#list_of_kcov_folders[@]}" -eq 1 ]; then
  coverage_json="${list_of_kcov_folders[0]}/specs-1/coverage.json"
else
  kcov --merge "$out/kcov-merged" "${list_of_kcov_folders[@]}"
  coverage_json="$out/kcov-merged/kcov-merged/coverage.json"
fi

# Prints the report for one scope and returns its status: FLOOR_FILE (left out
# only when it is missing and COVERAGE_ALLOW_MISSING_FLOOR=1), then the scope
# options for coverage_report.cr.
report_scope() {
  local floor_file="$1"
  shift
  local list_of_floor_arguments=()
  if [ -f "$floor_file" ]; then list_of_floor_arguments=("$floor_file"); fi
  "$crystal" run scripts/coverage_report.cr -- "$coverage_json" ${list_of_floor_arguments[@]+"${list_of_floor_arguments[@]}"} "$@"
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
