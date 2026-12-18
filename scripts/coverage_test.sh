#!/usr/bin/env bash
# Tests scripts/coverage.sh at its edges with stand-ins for kcov and for
# `crystal build` (the report itself runs on the real compiler): one group and
# several, blank group lines, a failing or empty groups command, a missing,
# met or missed floor, a second floor (COVERAGE_PART), and a failing spec.
# CI runs it before each coverage measurement.
#
#   scripts/coverage_test.sh
set -euo pipefail

real_crystal="$(command -v "${CRYSTAL:-crystal}")"
repository="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

mkdir -p "$scratch/bin"
# `crystal build ... -o BINARY ...` makes an empty BINARY; every other command
# goes to the real compiler.
cat > "$scratch/bin/crystal" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = build ]; then
  while [ "$#" -gt 0 ]; do
    if [ "$1" = -o ]; then : > "$2"; echo "build $*" >> "$STUB_LOG"; exit 0; fi
    shift
  done
  exit 1
fi
exec "$REAL_CRYSTAL" "$@"
STUB
# kcov OPTIONS OUT BINARY ... writes OUT/<binary name>/coverage.json from
# STUB_GROUP_JSON_<n> (n from the binary name) and exits STUB_KCOV_STATUS_<n>;
# kcov --merge OUT DIR... writes OUT/kcov-merged/coverage.json from
# STUB_MERGED_JSON.
cat > "$scratch/bin/kcov" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = --merge ]; then
  mkdir -p "$2/kcov-merged"
  printf '%s' "$STUB_MERGED_JSON" > "$2/kcov-merged/coverage.json"
  echo "merge $*" >> "$STUB_LOG"
  exit 0
fi
shift
out="$1" binary="$2"
name="$(basename "$binary")"
number="${name#specs-}"
mkdir -p "$out/$name"
json_variable="STUB_GROUP_JSON_$number"
status_variable="STUB_KCOV_STATUS_$number"
printf '%s' "${!json_variable}" > "$out/$name/coverage.json"
echo "kcov $name" >> "$STUB_LOG"
exit "${!status_variable:-0}"
STUB
chmod +x "$scratch/bin/crystal" "$scratch/bin/kcov"

project="$scratch/project"
mkdir -p "$project/scripts" "$project/spec/a" "$project/src"
cp "$repository/scripts/coverage.sh" "$repository/scripts/coverage_report.cr" "$project/scripts/"
: > "$project/spec/a/one_spec.cr"
: > "$project/spec/two_spec.cr"

export REAL_CRYSTAL="$real_crystal" STUB_LOG="$scratch/log"
export PATH="$scratch/bin:$PATH"
unset CRYSTAL GITHUB_STEP_SUMMARY

json_for() { # FILE COVERED TOTAL
  printf '{"files": [{"file": "%s/src/%s", "covered_lines": "%s", "total_lines": "%s"}]}' "$project" "$1" "$2" "$3"
}

list_of_failures=()
passes=0
# expect NAME STATUS ENV... : runs coverage.sh in the project with ENV and
# checks its exit status; the output stays in $scratch/out.
expect() {
  local name="$1" wanted="$2"
  shift 2
  : > "$STUB_LOG"
  local status=0
  (cd "$project" && env "$@" scripts/coverage.sh > "$scratch/out" 2>&1) || status=$?
  if [ "$status" = "$wanted" ]; then
    passes=$((passes + 1))
  else
    list_of_failures+=("$name: exit $status, wanted $wanted")
    sed 's/^/    /' "$scratch/out" >&2
  fi
}
expect_no_build() { # NAME
  if [ -s "$STUB_LOG" ]; then list_of_failures+=("$1: something was built or measured"); else passes=$((passes + 1)); fi
}
expect_output() { # NAME TEXT
  if grep -qF -- "$2" "$scratch/out" "$STUB_LOG"; then passes=$((passes + 1)); else list_of_failures+=("$1: no \"$2\" in the output"); fi
}

echo "54.3" > "$project/.coverage-floor"
half="$(json_for x.cr 543 1000)"

expect "one group at the floor passes" 0 "STUB_GROUP_JSON_1=$half"
expect "an empty GITHUB_STEP_SUMMARY is ignored" 0 "STUB_GROUP_JSON_1=$half" GITHUB_STEP_SUMMARY=
: > "$scratch/summary"
expect "a run with a job summary passes" 0 "STUB_GROUP_JSON_1=$half" "GITHUB_STEP_SUMMARY=$scratch/summary"
if [ "$(grep -c '^## Line coverage' "$scratch/summary")" = 1 ]; then passes=$((passes + 1)); else list_of_failures+=("the job summary holds exactly one report (the self-test writes none)"); fi
expect_output "one group builds every spec file in one program" "(2 spec files)"
expect_output "one group reads its own report" "543 of 1000 lines"

echo "54.4" > "$project/.coverage-floor"
expect "one tenth below the floor fails" 1 "STUB_GROUP_JSON_1=$half"
echo "54.3" > "$project/.coverage-floor"

rm "$project/.coverage-floor"
expect "a missing floor file fails before any build" 64 "STUB_GROUP_JSON_1=$half"
expect_no_build "a missing floor file builds nothing"
expect "a missing floor file is allowed for the first measurement" 0 "STUB_GROUP_JSON_1=$half" COVERAGE_ALLOW_MISSING_FLOOR=1
echo "54.3" > "$project/.coverage-floor"

printf '#!/usr/bin/env bash\necho\necho spec/a/one_spec.cr\necho "  "\necho spec/two_spec.cr\n' > "$project/scripts/groups"
chmod +x "$project/scripts/groups"
expect "two groups after blank lines are merged" 0 COVERAGE_GROUPS_COMMAND=scripts/groups \
  "STUB_GROUP_JSON_1=$(json_for x.cr 1 1000)" "STUB_GROUP_JSON_2=$(json_for x.cr 2 1000)" "STUB_MERGED_JSON=$half"
expect_output "the groups are numbered without the blank lines" "group 2 of 2 (1 spec files)"
expect_output "the merged report is read" "543 of 1000 lines"

printf '#!/usr/bin/env bash\necho spec/a/one_spec.cr\nexit 3\n' > "$project/scripts/groups"
expect "a failing groups command fails before any build" 64 COVERAGE_GROUPS_COMMAND=scripts/groups "STUB_GROUP_JSON_1=$half"
expect_no_build "a failing groups command builds nothing"
printf '#!/usr/bin/env bash\necho\necho " "\n' > "$project/scripts/groups"
expect "a groups command that prints only blank lines fails" 64 COVERAGE_GROUPS_COMMAND=scripts/groups

expect "a failing spec fails the run with its status" 5 "STUB_GROUP_JSON_1=$half" STUB_KCOV_STATUS_1=5
expect_output "a failing spec still prints the coverage it reached" "543 of 1000 lines"

two_folders="$(printf '{"files": [{"file": "%s/src/cli.cr", "covered_lines": "60", "total_lines": "100"}, {"file": "%s/src/lsp/a.cr", "covered_lines": "30", "total_lines": "100"}]}' "$project" "$project")"
echo "30.0" > "$project/.coverage-floor-lsp"
echo "60.0" > "$project/.coverage-floor"
expect "two floors both met pass" 0 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp"
expect_output "the part's own scope is reported" "Line coverage of src/lsp/"
expect_output "the rest of src/ is reported" "Line coverage of src/ outside src/lsp/"
echo "30.1" > "$project/.coverage-floor-lsp"
expect "the part's floor missed fails" 1 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp"
expect "a one-word COVERAGE_PART fails" 64 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/"
expect "a three-word COVERAGE_PART fails" 64 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp extra"
expect_no_build "a malformed COVERAGE_PART builds nothing"
rm "$project/.coverage-floor-lsp"
expect "a missing part floor file fails" 64 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp"

rm "$project/spec/a/one_spec.cr" "$project/spec/two_spec.cr"
expect "no spec files fails" 64

for failure in ${list_of_failures[@]+"${list_of_failures[@]}"}; do echo "coverage_test failed: $failure" >&2; done
echo "coverage_test: $passes passed, ${#list_of_failures[@]} failed"
[ "${#list_of_failures[@]}" -eq 0 ]
