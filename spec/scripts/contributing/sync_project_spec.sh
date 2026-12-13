#!/usr/bin/env bash
# Drive the same pagination, validation and mutation path as the writer.
set -euo pipefail
export RUNNER_TEMP
RUNNER_TEMP=$(mktemp -d "${TMPDIR:-/tmp}/project-spec.XXXXXXXX")
trap 'rm -rf "$RUNNER_TEMP"' EXIT
export GITHUB_REPOSITORY=example/caller CONTRIBUTOR_BRANCH=main GH_TOKEN=fixture
script=scripts/contributing/sync_project.sh
cat > "$RUNNER_TEMP/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$RUNNER_TEMP/calls"
if [[ "$*" == *"--paginate"* ]]; then
  cat "$RUNNER_TEMP/pages"
else
  echo "$*" | grep -Fq 'project=P -f item=I -f field=S -f option='
  echo "MUTATION" >> "$RUNNER_TEMP/calls"
  echo I
fi
STUB
chmod +x "$RUNNER_TEMP/gh"
export PATH="$RUNNER_TEMP:$PATH"
PROJECT_NUMBER=none bash "$script"
test ! -e "$RUNNER_TEMP/calls"
for invalid in '' -1 0 01 1.5 2147483648; do
  if PROJECT_NUMBER="$invalid" bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
  grep -Fxq 'Expected none or a project number from 1 to 2147483647.' "$RUNNER_TEMP/error"
done
test ! -e "$RUNNER_TEMP/calls"
if GH_TOKEN='' PROJECT_NUMBER=1 bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
grep -Fq 'A project token is required' "$RUNNER_TEMP/error"
test ! -e "$RUNNER_TEMP/calls"

check() {
  local current=$1 state=$2 holder=$3 pr=$4 expected=$5 number=$6
  jq -n --arg current "$current" --arg state "$state" --arg holder "$holder" --arg pr "$pr" '
    def page($repo):
      {data:{repositoryOwner:{projectV2:{
        id:"P",field:{id:"S",options:[
          {name:"Ready",id:"R"},{name:"Claimed",id:"C"},{name:"In review",id:"V"},{name:"Done",id:"D"}]},
        items:{nodes:[{id:"I",isArchived:false,fieldValueByName:{name:$current},content:{
          number:12,repository:{nameWithOwner:$repo},state:$state,
          assignees:(if $holder == "" then {totalCount:0,nodes:[]} else {totalCount:1,nodes:[{login:$holder}]} end),
          closedByPullRequestsReferences:
            (if $pr == "none" then {totalCount:0,nodes:[]}
             else {totalCount:1,nodes:[{state:"OPEN",isDraft:($pr == "draft"),author:{login:"alice"},
               baseRefName:"main",repository:{nameWithOwner:"example/caller"}}]} end)
        }}]}
      }}}};
    page("other/repo"), page("example/caller")' > "$RUNNER_TEMP/pages"
  : > "$RUNNER_TEMP/calls"
  PROJECT_NUMBER="$number" bash "$script"
  grep -Fq -- "-F number=$number" "$RUNNER_TEMP/calls"
  if [[ "$expected" == unchanged ]]; then
    ! grep -q 'updateProjectV2ItemFieldValue' "$RUNNER_TEMP/calls" || exit 1
  else
    test "$(grep -Fxc 'MUTATION' "$RUNNER_TEMP/calls")" = 1
    grep -Fq -- "-f option=$expected " "$RUNNER_TEMP/calls"
  fi
}
check Ready OPEN '' none unchanged 1
check Ready OPEN alice none C 2147483647
check Claimed OPEN alice draft unchanged 6
check Claimed OPEN alice ready V 6
check 'In review' OPEN alice draft C 6
check 'In review' OPEN alice none C 6
check Claimed OPEN bob ready unchanged 6
check Claimed OPEN '' ready R 6
check 'In review' CLOSED alice none D 6
check Done OPEN '' none R 6
check Blocked OPEN alice ready unchanged 6
echo "Project reconciliation passed"
