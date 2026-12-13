# A pull request counts only while a holder has it ready for this branch.
def target:
  if .state == "CLOSED" then "Done"
  elif .state != "OPEN" then error("Unknown issue state")
  elif .assignees.totalCount == 0 then
    # ClaimIssueForCommenter reserves a labeled issue even without an assignee.
    if .labels.totalCount != (.labels.nodes | length) then error("Incomplete issue label list")
    elif any(.labels.nodes[]; (.name | ascii_downcase) == ($claim_label | ascii_downcase)) then "Claimed"
    else "Ready" end
  elif .assignees.totalCount != (.assignees.nodes | length) or
       .closedByPullRequestsReferences.totalCount != (.closedByPullRequestsReferences.nodes | length)
  then error("Incomplete assignment or pull request list")
  else
    [.assignees.nodes[].login] as $holders |
    if any(.closedByPullRequestsReferences.nodes[];
           .state == "OPEN" and .isDraft == false and .baseRefName == $branch and
           .repository.nameWithOwner == $repo and
           (.author.login as $login | $holders | index($login) != null))
    then "In review" else "Claimed" end
  end;

# Run the filter once with -n. With implicit input iteration, a successful
# later page can mask an earlier error. Require at least one response.
((try input catch error("Expected a project page")), inputs) |
.data.repositoryOwner.projectV2 as $project |
($project.field.options | map({key: .name, value: .id}) | from_entries) as $options |
if ($project.id and $project.field.id and $options.Ready and $options.Claimed and
    $options["In review"] and $options.Done) then
  $project.items.nodes[] |
  select(.isArchived == false and .content.repository.nameWithOwner == $repo) |
  select(.fieldValueByName.name != "Blocked") |
  (.content | target) as $next |
  select(.fieldValueByName.name != $next) |
  [$project.id, .id, $project.field.id, $options[$next], (.fieldValueByName.name | tojson | @base64)] | @tsv
else error("Expected a project with Ready, Claimed, In review and Done statuses") end
