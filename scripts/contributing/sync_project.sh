#!/usr/bin/env bash
# Refresh existing issue cards. Membership belongs to the project's auto-add
# rules. Recompute from live data so delayed events and retries converge.
set -euo pipefail
case "$PROJECT_NUMBER" in
  none) exit 0 ;;
  *) [[ "$PROJECT_NUMBER" =~ ^[1-9][0-9]{0,9}$ ]] && (( PROJECT_NUMBER <= 2147483647 )) ||
       { echo "Expected none or a project number from 1 to 2147483647." >&2; exit 1; } ;;
esac
: "${GH_TOKEN:?A project token is required for board updates.}"
: "${CONTRIBUTOR_BRANCH:?A default branch is required.}"
: "${CONTRIBUTOR_CLAIM_LABEL:?A claim label is required for board updates.}"
: "${GITHUB_REPOSITORY:?A repository is required.}"
"$RUNNER_TEMP/contributor_process" validate-policy
directory=$(dirname "$0")
query='query($owner:String!, $number:Int!, $endCursor:String) {
  repositoryOwner(login:$owner) {
    ... on ProjectV2Owner {
      projectV2(number:$number) {
        id
        field(name:"Status") {
          ... on ProjectV2SingleSelectField { id options { id name } }
        }
        items(first:50,after:$endCursor) {
          pageInfo { hasNextPage endCursor }
          nodes {
            id isArchived
            fieldValueByName(name:"Status") {
              ... on ProjectV2ItemFieldSingleSelectValue { name }
            }
            content {
              ... on Issue {
                number state repository { nameWithOwner }
                labels(first:100) { totalCount nodes { name } }
                assignees(first:100) { totalCount nodes { login } }
                closedByPullRequestsReferences(first:100,includeClosedPrs:false) {
                  totalCount
                  nodes {
                    state isDraft author { login } baseRefName repository { nameWithOwner }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}'
mutation='mutation($project:ID!, $item:ID!, $field:ID!, $option:String!) {
  updateProjectV2ItemFieldValue(input:{
    projectId:$project, itemId:$item, fieldId:$field, value:{singleSelectOptionId:$option}
  }) { projectV2Item { id } }
}'
# Finish reading and validating every page before writing any changes.
updates="$RUNNER_TEMP/contributor-updates.tsv"
gh api graphql --paginate -f query="$query" -f owner="${GITHUB_REPOSITORY%/*}" -F number="$PROJECT_NUMBER" |
  jq -nr --arg repo "$GITHUB_REPOSITORY" --arg branch "$CONTRIBUTOR_BRANCH" \
    --arg claim_label "$CONTRIBUTOR_CLAIM_LABEL" \
    -f "$directory/project_updates.jq" > "$updates"
current_item='query($item:ID!) {
  node(id:$item) {
    ... on ProjectV2Item {
      id isArchived project { id }
      fieldValueByName(name:"Status") {
        ... on ProjectV2ItemFieldSingleSelectValue { name }
      }
    }
  }
}'
while IFS=$'\t' read -r project item field option observed; do
  # A maintainer may have changed or archived the card while we read later
  # pages. Recheck immediately before the write and defer any changed card.
  decision=$(gh api graphql -f query="$current_item" -f item="$item" |
    jq -er --arg project "$project" --arg item "$item" --arg observed "$observed" '
      .data.node |
      if .id != $item or .project.id != $project then error("Unexpected project item")
      elif .isArchived != false or .fieldValueByName.name == "Blocked" or
           (.fieldValueByName.name | tojson | @base64) != $observed then "defer"
      else "write" end')
  [[ "$decision" == write ]] || continue
  gh api graphql -f query="$mutation" -f project="$project" -f item="$item" \
    -f field="$field" -f option="$option" --jq '.data.updateProjectV2ItemFieldValue.projectV2Item.id' |
    grep -Fxq -- "$item"
done < "$updates"
