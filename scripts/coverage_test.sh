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
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$scratch"' EXIT

mkdir -p "$scratch/bin"
# `crystal build ... -o BINARY ...` makes an empty BINARY; every other command
# goes to the real compiler.
cat > "$scratch/bin/crystal" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = build ]; then
  echo "build $*" >> "$STUB_LOG"
  echo "compiler GC ${GC_FREE_SPACE_DIVISOR:-} ${GC_MARKERS:-}" >> "$STUB_LOG"
  for argument in "$@"; do
    case "$argument" in *.cr) sed 's/^/entry: /' "$argument" >> "$STUB_LOG" ;; esac
  done
  while [ "$#" -gt 0 ]; do
    if [ "$1" = -o ]; then : > "$2"; exit 0; fi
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
  echo stub > "$2/kcov-merged/cobertura.xml"
  echo "merge $*" >> "$STUB_LOG"
  exit 0
fi
echo "include $1" >> "$STUB_LOG"
echo "collector resends signals: ${GC_RETRY_SIGNALS-unset}" >> "$STUB_LOG"
shift
out="$1" binary="$2"
name="$(basename "$binary")"
number="${name#specs-}"
mkdir -p "$out/$name"
json_variable="STUB_GROUP_JSON_$number"
status_variable="STUB_KCOV_STATUS_$number"
printf '%s' "${!json_variable}" > "$out/$name/coverage.json"
echo "kcov $name $*" >> "$STUB_LOG"
if [ "$STUB_MISSING_REPORT" != "$number" ]; then echo stub > "$out/$name/cobertura.xml"; fi
if [ "$STUB_MISSING_JUNIT" != "$number" ]; then
  while [ "$#" -gt 1 ]; do
    if [ "$1" = --junit_output ]; then echo '<testcase name="stub"/>' > "$2"; break; fi
    shift
  done
fi
exit "${!status_variable:-0}"
STUB
chmod +x "$scratch/bin/crystal" "$scratch/bin/kcov"

project="$scratch/project"
mkdir -p "$project/scripts" "$project/spec/a" "$project/src"
cp "$repository/scripts/coverage.sh" "$repository/scripts/coverage_report.cr" "$project/scripts/"
: > "$project/spec/a/one_spec.cr"
: > "$project/spec/two_spec.cr"

export REAL_CRYSTAL="$real_crystal" STUB_LOG="$scratch/log"
# A cache of its own, so test runs on a shared machine never race on the
# compiled `crystal run` program.
export CRYSTAL_CACHE_DIR="$scratch/crystal-cache"
export PATH="$scratch/bin:$PATH"
unset CRYSTAL GITHUB_STEP_SUMMARY

json_for() { # FILE COVERED TOTAL
  printf '{"files": [{"file": "%s/src/%s", "covered_lines": "%s", "total_lines": "%s"}]}' "$project" "$1" "$2" "$3"
}

list_of_failures=()
passes=0
# expect NAME STATUS ENV... [-- SPEC_FILE...] : runs coverage.sh in the project
# with ENV (and SPEC_FILE arguments) and checks its exit status; the output
# stays in $scratch/out.
expect() {
  local name="$1" wanted="$2"
  shift 2
  : > "$STUB_LOG"
  local status=0
  local list_of_settings=() list_of_arguments=()
  while [ "$#" -gt 0 ]; do
    if [ "$1" = -- ]; then shift; list_of_arguments=("$@"); break; fi
    list_of_settings+=("$1"); shift
  done
  (cd "$project" && env ${list_of_settings[@]+"${list_of_settings[@]}"} scripts/coverage.sh ${list_of_arguments[@]+"${list_of_arguments[@]}"} > "$scratch/out" 2>&1) || status=$?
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
expect_output "the build gets one entry file that requires each spec from the output folder, in order" "entry: require \"../spec/a/one_spec.cr\""
if grep -n '^entry: ' "$STUB_LOG" | tail -1 | grep -qF "require \"../spec/two_spec.cr\""; then passes=$((passes + 1)); else list_of_failures+=("the entry file requires spec/two_spec.cr last"); fi
if grep '^build ' "$STUB_LOG" | grep -q '_spec\.cr'; then list_of_failures+=("no spec file is passed to the build as an argument"); else passes=$((passes + 1)); fi

expect_output "kcov counts the canonical src folder" "include --include-path=$project/src"
expect_output "the collector waits for slow signals under kcov (#2378)" "collector resends signals: 0"
expect "a caller's GC_RETRY_SIGNALS does not turn resending back on" 0 "STUB_GROUP_JSON_1=$half" GC_RETRY_SIGNALS=1
expect_output "a caller's GC_RETRY_SIGNALS is replaced" "collector resends signals: 0"
ln -s "$project" "$scratch/project-link"
: > "$STUB_LOG"
if (cd "$scratch/project-link" && env "STUB_GROUP_JSON_1=$half" scripts/coverage.sh > "$scratch/out" 2>&1) \
  && grep -qxF "include --include-path=$project/src" "$STUB_LOG"; then
  passes=$((passes + 1))
else
  list_of_failures+=("a checkout reached through a symlink counts its canonical src folder")
fi
rm "$scratch/project-link"
expect "an empty spec file argument fails" 64 "STUB_GROUP_JSON_1=$half" -- ""
expect_output "an empty spec file argument fails: the refusal names its reason" "coverage: no spec files to measure"
expect_no_build "an empty spec file argument builds nothing"
expect "named spec files are the only ones measured" 0 "STUB_GROUP_JSON_1=$half" -- spec/two_spec.cr
expect_output "a named spec file is required" "entry: require \"../spec/two_spec.cr\""
if grep -qF "one_spec.cr" "$STUB_LOG"; then list_of_failures+=("an unnamed spec file stays out"); else passes=$((passes + 1)); fi
mkdir -p "$project/coverage" && echo keep > "$project/coverage/earlier-output"
expect "a named spec file that does not exist fails" 64 "STUB_GROUP_JSON_1=$half" -- spec/none_spec.cr
expect_output "a named spec file that does not exist fails: the refusal names its reason" "coverage: no spec file spec/none_spec.cr"
if [ -f "$project/coverage/earlier-output" ]; then passes=$((passes + 1)); else list_of_failures+=("a refused spec file leaves the earlier output alone"); fi
expect "a named spec file written ./spec/... is accepted" 0 "STUB_GROUP_JSON_1=$half" -- ./spec/two_spec.cr
expect "a named spec file outside this folder is refused" 64 "STUB_GROUP_JSON_1=$half" -- "$project/spec/two_spec.cr"
expect_output "a named spec file outside this folder is refused: the refusal names its reason" "coverage: refused spec file"
expect "COVERAGE_BUILD_FLAGS reach the build" 0 "STUB_GROUP_JSON_1=$half" "COVERAGE_BUILD_FLAGS=-Dalpha --link-flags=-s"
expect_output "both build flags are passed" "build build --debug -Dalpha --link-flags=-s -o"
expect "a missing compiler fails before any build" 64 "STUB_GROUP_JSON_1=$half" CRYSTAL=no-such-crystal
expect_output "a missing compiler fails before any build: the refusal names its reason" "coverage: no-such-crystal is not on PATH"
expect_no_build "a missing compiler builds nothing"

echo "54.4" > "$project/.coverage-floor"
expect "one tenth below the floor fails" 1 "STUB_GROUP_JSON_1=$half"
expect_output "one tenth below the floor names the floor it missed" "is below the floor of 54.4%"
echo "54.3" > "$project/.coverage-floor"

rm "$project/.coverage-floor"
expect "a missing floor file fails before any build" 64 "STUB_GROUP_JSON_1=$half"
expect_output "a missing floor file fails before any build: the refusal names its reason" "coverage: no floor file .coverage-floor"
expect_no_build "a missing floor file builds nothing"
expect "a missing floor file is allowed for the first measurement" 0 "STUB_GROUP_JSON_1=$half" COVERAGE_ALLOW_MISSING_FLOOR=1
echo "54.3" > "$project/.coverage-floor"

printf '#!/usr/bin/env bash\necho\necho spec/a/one_spec.cr\necho "  "\necho spec/two_spec.cr\n' > "$project/scripts/groups"
chmod +x "$project/scripts/groups"
expect "two groups after blank lines are merged" 0 COVERAGE_GROUPS_COMMAND=scripts/groups \
  "STUB_GROUP_JSON_1=$(json_for x.cr 1 1000)" "STUB_GROUP_JSON_2=$(json_for x.cr 2 1000)" "STUB_MERGED_JSON=$half"
if [ "$(grep -cxF "collector resends signals: 0" "$STUB_LOG")" = 2 ]; then passes=$((passes + 1)); else list_of_failures+=("the collector waits for slow signals in every group"); fi
expect_output "the groups are numbered without the blank lines" "group 2 of 2 (1 spec files)"
expect_output "the merged report is read" "543 of 1000 lines"

printf '#!/usr/bin/env bash\necho spec/a/one_spec.cr\nexit 3\n' > "$project/scripts/groups"
expect "a failing groups command fails before any build" 64 COVERAGE_GROUPS_COMMAND=scripts/groups "STUB_GROUP_JSON_1=$half"
expect_output "a failing groups command fails before any build: the refusal names its reason" "coverage: COVERAGE_GROUPS_COMMAND failed"
expect_no_build "a failing groups command builds nothing"
expect "a groups pipeline whose first stage fails fails" 64 "COVERAGE_GROUPS_COMMAND=false | echo spec/a/one_spec.cr" "STUB_GROUP_JSON_1=$half"
expect_output "a groups pipeline whose first stage fails fails: the refusal names its reason" "coverage: COVERAGE_GROUPS_COMMAND failed"
expect_no_build "a failing groups pipeline builds nothing"
expect "a groups command that prints one group is read without a merge" 0 "COVERAGE_GROUPS_COMMAND=echo spec/two_spec.cr" "STUB_GROUP_JSON_1=$half"
expect_output "one printed group is measured on its own" "543 of 1000 lines"
if grep -q '^merge ' "$STUB_LOG"; then list_of_failures+=("one printed group is not merged"); else passes=$((passes + 1)); fi
printf '#!/usr/bin/env bash\necho\necho " "\n' > "$project/scripts/groups"
expect "a groups command that prints only blank lines fails" 64 COVERAGE_GROUPS_COMMAND=scripts/groups
expect_output "a groups command that prints only blank lines fails: the refusal names its reason" "coverage: no spec files to measure"
expect_no_build "a groups command that prints only blank lines builds nothing"

expect "a failing spec fails the run with its status" 5 "STUB_GROUP_JSON_1=$half" STUB_KCOV_STATUS_1=5
expect_output "a failing spec still prints the coverage it reached" "543 of 1000 lines"
expect_output "a failing spec names its status" "coverage: the specs failed under kcov (status 5)"
expect "a failing first group fails the run although the second passes" 6 COVERAGE_GROUPS_COMMAND="printf 'spec/a/one_spec.cr\nspec/two_spec.cr\n'" \
  "STUB_GROUP_JSON_1=$half" "STUB_GROUP_JSON_2=$half" "STUB_MERGED_JSON=$half" STUB_KCOV_STATUS_1=6
expect_output "the group after a failing one still runs" "kcov specs-2"

two_folders="$(printf '{"files": [{"file": "%s/src/cli.cr", "covered_lines": "60", "total_lines": "100"}, {"file": "%s/src/lsp/a.cr", "covered_lines": "30", "total_lines": "100"}]}' "$project" "$project")"
echo "30.0" > "$project/.coverage-floor-lsp"
echo "60.0" > "$project/.coverage-floor"
expect "two floors both met pass" 0 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp"
expect_output "the part's own scope is reported" "Line coverage of src/lsp/"
expect_output "the rest of src/ is reported" "Line coverage of src/ outside src/lsp/"
echo "60.1" > "$project/.coverage-floor"
expect "the main floor missed while the part's floor is met fails" 1 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp"
expect_output "the main floor missed names the rest of src/" "of src/ outside src/lsp/ is below the floor of 60.1%"
echo "60.0" > "$project/.coverage-floor"
echo "30.1" > "$project/.coverage-floor-lsp"
expect "the part's floor missed fails" 1 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp"
expect_output "the part's floor missed names the part" "of src/lsp/ is below the floor of 30.1%"
expect "a one-word COVERAGE_PART fails" 64 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/"
expect_output "a one-word COVERAGE_PART fails: the refusal names its reason" "coverage: COVERAGE_PART is"
expect_no_build "a one-word COVERAGE_PART builds nothing"
expect "a three-word COVERAGE_PART fails" 64 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp extra"
expect_output "a three-word COVERAGE_PART fails: the refusal names its reason" "coverage: COVERAGE_PART is"
expect_no_build "a malformed COVERAGE_PART builds nothing"
rm "$project/.coverage-floor-lsp"
expect "a missing part floor file fails" 64 "STUB_GROUP_JSON_1=$two_folders" "COVERAGE_PART=src/lsp/ .coverage-floor-lsp"
expect_output "a missing part floor file fails: the refusal names its reason" "coverage: no floor file .coverage-floor-lsp"

echo "54.3" > "$project/.coverage-floor"
mkdir -p "$project/coverage" && echo keep > "$project/coverage/earlier-output"
for unsafe in . .. /tmp ../x a/../b; do
  expect "COVERAGE_DIR=$unsafe is refused" 64 "STUB_GROUP_JSON_1=$half" "COVERAGE_DIR=$unsafe"
  expect_output "COVERAGE_DIR=$unsafe is refused: the refusal names its reason" "coverage: COVERAGE_DIR must be a folder inside this one"
  if [ -f "$project/coverage/earlier-output" ]; then passes=$((passes + 1)); else list_of_failures+=("COVERAGE_DIR=$unsafe leaves the earlier output alone"); fi
  expect_no_build "COVERAGE_DIR=$unsafe builds nothing"
done
rm -rf "$project/coverage"
expect "an empty COVERAGE_DIR falls back to coverage" 0 "STUB_GROUP_JSON_1=$half" "COVERAGE_DIR="
if [ -f "$project/coverage/specs-1.cr" ]; then passes=$((passes + 1)); else list_of_failures+=("an empty COVERAGE_DIR writes to coverage/"); fi
expect "COVERAGE_DIR=out/cov is used" 0 "STUB_GROUP_JSON_1=$half" "COVERAGE_DIR=out/cov"
if [ -d "$project/out/cov" ]; then passes=$((passes + 1)); else list_of_failures+=("COVERAGE_DIR=out/cov holds the output"); fi
expect_output "a deeper COVERAGE_DIR requires back to the project" "entry: require \"../../spec/a/one_spec.cr\""
mkdir -p "$scratch/bin-without-kcov"
ln -sf "$scratch/bin/crystal" "$scratch/bin-without-kcov/crystal"
ln -sf "$(command -v bash)" "$scratch/bin-without-kcov/bash"
expect "a missing kcov fails before any build" 64 "STUB_GROUP_JSON_1=$half" "PATH=$scratch/bin-without-kcov"
expect_output "a missing kcov fails before any build: the refusal names its reason" "coverage: kcov is not on PATH"
expect_no_build "a missing kcov builds nothing"

rm "$project/spec/a/one_spec.cr" "$project/spec/two_spec.cr"
expect "no spec files fails" 64
expect_output "no spec files fails: the refusal names its reason" "coverage: no spec files to measure"
expect_no_build "no spec files builds nothing"

# Exercise the real planner against a four-file tracked suite.
mkdir -p "$project/spec/amber/server"
: > "$project/spec/amber/server/request_slot_leak_fuzz_spec.cr"
: > "$project/spec/three_spec.cr"
: > "$project/spec/a/one_spec.cr"
: > "$project/spec/two_spec.cr"
cp "$repository"/scripts/{coverage_groups.sh,coverage_parts.rb,ci_spec_parts.rb} "$project/scripts/"
(cd "$project" && git init -q && git add spec)
expect "failed part keeps its status" 5 STUB_KCOV_STATUS_1=5 -- --part 2
expect_output "failed part is named" "coverage: part 2 failed (status 5)"
expect "the writer runs alone before the floor" 0 -- --part 5
expect_output "parts keep full symbols in one module" "build build --debug --single-module -o"
expect_output "collection settings reach the build" "compiler GC 10 1"
expect_output "writer tag reaches kcov" "--tag slot_writers"
expect "the other examples run together" 0 -- --part 2
expect_output "complement reaches kcov" "--tag ~slot_writers"
expect "a missing part number fails" 1 -- --part
expect_output "missing number names the range" "coverage: expected part 1 through 5"
expect_no_build "a missing number builds nothing"
expect "a second number fails" 1 -- --part 2 3
expect_output "extra number names the range" "coverage: expected part 1 through 5"
expect_no_build "a second number builds nothing"

# Eight files produce two programs per group. Part 2 holds the slot file.
for file in a/zero amber/server/zz three_more two_more; do : > "$project/spec/${file}_spec.cr"; done
(cd "$project" && git add spec)
expect "both halves contribute to one report" 0 -- --part 2
expect_output "part runs the later program" "kcov specs-2"
expect_output "part merges both outputs" "merge $project/coverage/kcov-merged $project/coverage/kcov-1 $project/coverage/kcov-2"
expect "a failed second half fails the part" 5 STUB_KCOV_STATUS_2=5 -- --part 2
expect_output "a failed second half names the part" "coverage: part 2 failed (status 5)"
if [ -f "$project/coverage/cobertura.xml" ]; then list_of_failures+=("a failed part published a report"); else passes=$((passes + 1)); fi

expect "an absent first report fails before merge" 1 STUB_MISSING_REPORT=1 -- --part 2
expect_output "missing first input" "coverage: part 2 missing results for program 1"
expect "an absent second example list fails before merge" 1 STUB_MISSING_JUNIT=2 -- --part 2
expect_output "missing last input" "coverage: part 2 missing results for program 2"

for failure in ${list_of_failures[@]+"${list_of_failures[@]}"}; do echo "coverage_test failed: $failure" >&2; done
echo "coverage_test: $passes passed, ${#list_of_failures[@]} failed"
[ "${#list_of_failures[@]}" -eq 0 ]
