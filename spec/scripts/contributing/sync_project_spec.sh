#!/usr/bin/env bash
# Drive the same pagination, validation and mutation path as the writer.
set -euo pipefail
program="${RUNNER_TEMP:?Set RUNNER_TEMP to the contributor program directory.}/contributor_process"
export RUNNER_TEMP
RUNNER_TEMP=$(mktemp -d "${TMPDIR:-/tmp}/project-spec.XXXXXXXX")
trap 'rm -rf "$RUNNER_TEMP"' EXIT
ln -s "$program" "$RUNNER_TEMP/contributor_process"
export GITHUB_REPOSITORY=example/caller CONTRIBUTOR_BRANCH=main GH_TOKEN=fixture
export CONTRIBUTOR_CLAIM_LABEL='in progress'
script=scripts/contributing/sync_project.sh
cat > "$RUNNER_TEMP/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$RUNNER_TEMP/calls"
if [[ "$*" == *"--paginate"* ]]; then
  cat "$RUNNER_TEMP/pages"
elif [[ "$*" == *"node(id:"* ]]; then
  echo "RECHECK" >> "$RUNNER_TEMP/calls"
  jq -s --arg change "${CARD_CHANGE:-}" '
    .[-1].data.repositoryOwner.projectV2.items.nodes[-1] |
    .project = {id:"P"} |
    if $change == "archived" then .isArchived = true
    elif $change != "" then .fieldValueByName.name = $change
    else . end | {data:{node:.}}' "$RUNNER_TEMP/pages"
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
if CONTRIBUTOR_CLAIM_LABEL='' PROJECT_NUMBER=1 bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
grep -Fq 'A claim label is required for board updates.' "$RUNNER_TEMP/error"
if CONTRIBUTOR_CLAIM_LABEL='bad,label' PROJECT_NUMBER=1 bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
grep -Fq 'Expected a claim label of 1 to 50 characters starting with a letter or digit.' "$RUNNER_TEMP/error"
if CONTRIBUTOR_BRANCH='bad..branch' PROJECT_NUMBER=1 bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
grep -Fq 'Expected a branch of 1 to 255 ASCII characters with valid path components.' "$RUNNER_TEMP/error"
test ! -e "$RUNNER_TEMP/calls"

check() {
  local current=$1 state=$2 holder=$3 pr=$4 expected=$5 number=$6
  jq -n --arg current "$current" --arg state "$state" --arg holder "$holder" --arg pr "$pr" --arg label "${7:-}" '
    def page($repo):
      {data:{repositoryOwner:{projectV2:{
        id:"P",field:{id:"S",options:[
          {name:"Ready",id:"R"},{name:"Claimed",id:"C"},{name:"In review",id:"V"},{name:"Done",id:"D"}]},
        items:{nodes:[{id:"I",isArchived:false,fieldValueByName:{name:$current},content:{
          number:12,repository:{nameWithOwner:$repo},state:$state,
          labels:(if $label == "" then {totalCount:0,nodes:[]} else {totalCount:1,nodes:[{name:$label}]} end),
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
for change in Blocked archived 'In review'; do
  CARD_CHANGE="$change" check Ready OPEN alice none unchanged 6
  test "$(grep -Fxc RECHECK "$RUNNER_TEMP/calls")" = 1
done
check Ready OPEN '' none C 6 'in progress'
check Ready OPEN '' none C 6 'In Progress'
check Claimed OPEN '' none unchanged 6 'IN PROGRESS'
check Claimed OPEN '' none R 6 'In Progress!'
check Claimed OPEN '' none R 6 ''
check Claimed OPEN '' ready unchanged 6 'in progress'
check Claimed OPEN '' none R 6 claimed
check Claimed OPEN '' none R 6
check Claimed CLOSED '' none D 6 'in progress'

# A later incomplete page must stop the entire run before its first write.
jq 'if .data.repositoryOwner.projectV2.items.nodes[0].content.repository.nameWithOwner == "example/caller"
    then .data.repositoryOwner.projectV2.items.nodes[0].content |= (.state = "OPEN" | .labels.totalCount = 2)
    else .data.repositoryOwner.projectV2.items.nodes[0].content.repository.nameWithOwner = "example/caller"
    end' "$RUNNER_TEMP/pages" > "$RUNNER_TEMP/incomplete"
mv "$RUNNER_TEMP/incomplete" "$RUNNER_TEMP/pages"
: > "$RUNNER_TEMP/calls"
if PROJECT_NUMBER=6 bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
grep -Fq 'Incomplete issue label list' "$RUNNER_TEMP/error"
if grep -q 'MUTATION' "$RUNNER_TEMP/calls"; then exit 1; fi

# A valid final page must never erase an earlier validation failure.
mv "$RUNNER_TEMP/pages" "$RUNNER_TEMP/original"
for order in '.[1], .[0]' '.[0], .[1], .[0]'; do
  jq -s "$order" "$RUNNER_TEMP/original" > "$RUNNER_TEMP/pages"
  : > "$RUNNER_TEMP/calls"
  if PROJECT_NUMBER=6 bash "$script" 2>"$RUNNER_TEMP/error"; then
    echo "Expected an incomplete project page to stop updates" >&2
    exit 1
  fi
  grep -Fq 'Incomplete issue label list' "$RUNNER_TEMP/error"
  if grep -q 'MUTATION' "$RUNNER_TEMP/calls"; then exit 1; fi
done
: > "$RUNNER_TEMP/pages"
: > "$RUNNER_TEMP/calls"
if PROJECT_NUMBER=6 bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
grep -Fq 'Expected a project page' "$RUNNER_TEMP/error"
if grep -q 'MUTATION' "$RUNNER_TEMP/calls"; then exit 1; fi
mv "$RUNNER_TEMP/original" "$RUNNER_TEMP/pages"

# The first 50 cards are archived. Card 51 has the matching holder and
# ready pull request in the last slot of each 100-entry connection.
jq -s '
  .[0] | .data.repositoryOwner.projectV2.items.nodes[0] |= (
    .fieldValueByName.name = "Claimed" |
    .content.state = "OPEN" |
    .content.assignees = {totalCount:100,nodes:
      ([range(99) | {login:("other" + tostring)}] + [{login:"alice"}])} |
    .content.closedByPullRequestsReferences = {totalCount:100,nodes:
      [range(100) | {state:"OPEN",isDraft:(. != 99),author:{login:"alice"},
        baseRefName:"main",repository:{nameWithOwner:"example/caller"}}]}
  ) | . as $active |
  (.data.repositoryOwner.projectV2.items.nodes |=
    [.[0] as $card | range(50) | $card + {isArchived:true}]), $active
' "$RUNNER_TEMP/pages" > "$RUNNER_TEMP/complete"
cp "$RUNNER_TEMP/complete" "$RUNNER_TEMP/pages"
: > "$RUNNER_TEMP/calls"
PROJECT_NUMBER=6 bash "$script"
test "$(grep -Fxc 'MUTATION' "$RUNNER_TEMP/calls")" = 1
grep -Fq -- '-f option=V ' "$RUNNER_TEMP/calls"
grep -Fq 'items(first:50,after:$endCursor)' "$RUNNER_TEMP/calls"
grep -Fq 'assignees(first:100)' "$RUNNER_TEMP/calls"
grep -Fq 'closedByPullRequestsReferences(first:100,' "$RUNNER_TEMP/calls"

for field in assignees closedByPullRequestsReferences; do
  # First page proposes one write. The next page is missing entry 101.
  jq -s --arg field "$field" '.[1] | ., (.data.repositoryOwner.projectV2.items.nodes[0].content[$field].totalCount = 101)' \
    "$RUNNER_TEMP/complete" > "$RUNNER_TEMP/pages"
  : > "$RUNNER_TEMP/calls"
  if PROJECT_NUMBER=6 bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
  grep -Fq 'Incomplete assignment or pull request list' "$RUNNER_TEMP/error"
  if grep -q 'MUTATION' "$RUNNER_TEMP/calls"; then exit 1; fi
done

# With no assignee, the claim label can be the last of 100 labels.
jq -s '.[1] | .data.repositoryOwner.projectV2.items.nodes[0] |=
  (.fieldValueByName.name = "Ready" | .content.assignees = {totalCount:0,nodes:[]} |
   .content.labels = {totalCount:100,nodes:([range(99)|{name:tostring}] + [{name:"in progress"}])})' \
  "$RUNNER_TEMP/complete" > "$RUNNER_TEMP/pages"
: > "$RUNNER_TEMP/calls"
PROJECT_NUMBER=6 bash "$script"
grep -Fq -- '-f option=C ' "$RUNNER_TEMP/calls"
grep -Fq 'labels(first:100)' "$RUNNER_TEMP/calls"
cp "$RUNNER_TEMP/pages" "$RUNNER_TEMP/valid-labels"
for invalid in labels options; do
  cp "$RUNNER_TEMP/valid-labels" "$RUNNER_TEMP/pages"
  if [[ "$invalid" == labels ]]; then
    jq '.data.repositoryOwner.projectV2.items.nodes[0].content.labels.totalCount = 101' "$RUNNER_TEMP/pages" > "$RUNNER_TEMP/invalid"
    reason='Incomplete issue label list'
  else
    jq 'del(.data.repositoryOwner.projectV2.field.options[1])' "$RUNNER_TEMP/pages" > "$RUNNER_TEMP/invalid"
    reason='Expected a project with Ready, Claimed, In review and Done statuses'
  fi
  mv "$RUNNER_TEMP/invalid" "$RUNNER_TEMP/pages"
  : > "$RUNNER_TEMP/calls"
  if PROJECT_NUMBER=6 bash "$script" 2>"$RUNNER_TEMP/error"; then exit 1; fi
  grep -Fq "$reason" "$RUNNER_TEMP/error"
  if grep -q 'MUTATION' "$RUNNER_TEMP/calls"; then exit 1; fi
done
echo "Project reconciliation passed"

# A valid page with zero cards needs one read and no follow-up work.
jq -s '.[0] | .data.repositoryOwner.projectV2.items.nodes = []' "$RUNNER_TEMP/valid-labels" > "$RUNNER_TEMP/pages"
: > "$RUNNER_TEMP/calls"
PROJECT_NUMBER=6 bash "$script"
test "$(grep -Fc -- '--paginate' "$RUNNER_TEMP/calls")" = 1
if grep -Eq '^(RECHECK|MUTATION)$' "$RUNNER_TEMP/calls"; then exit 1; fi
echo "Empty project passed"
