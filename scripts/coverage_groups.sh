#!/usr/bin/env bash
# Prints the spec files `crystal spec` runs (spec/**/*_spec.cr), sorted, as
# COVERAGE_GROUP_COUNT groups of neighboring files, one group per line. The
# whole suite built with --debug as one program needs more memory than the
# coverage runners have, so scripts/coverage.sh builds and runs each group on
# its own and merges kcov's results (COVERAGE_GROUPS_COMMAND in coverage.yml).
set -euo pipefail

group_count="${COVERAGE_GROUP_COUNT:-4}"
[[ "$group_count" =~ ^[1-9][0-9]?$ ]] \
  || { echo "coverage_groups: COVERAGE_GROUP_COUNT is 1 to 99" >&2; exit 64; }

list_of_spec_files=()
while IFS= read -r spec_file; do list_of_spec_files+=("$spec_file"); done \
  < <(find spec -name '*_spec.cr' | LC_ALL=C sort)
file_count="${#list_of_spec_files[@]}"
[ "$file_count" -gt 0 ] || { echo "coverage_groups: no spec files under spec/" >&2; exit 66; }

for ((group = 0; group < group_count; group++)); do
  first=$((group * file_count / group_count))
  last=$(((group + 1) * file_count / group_count))
  [ "$last" -gt "$first" ] && echo "${list_of_spec_files[*]:first:last-first}"
done
exit 0
