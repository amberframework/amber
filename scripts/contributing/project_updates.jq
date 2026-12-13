# A pull request counts only while a holder has it ready for this branch.
def target:
  if .state == "CLOSED" then "Done"
  elif .state != "OPEN" then error("Unknown issue state")
  elif .assignees.totalCount == 0 then "Ready"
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

.data.repositoryOwner.projectV2 as $project |
($project.field.options | map({key: .name, value: .id}) | from_entries) as $options |
if ($project.id and $project.field.id and $options.Ready and $options.Claimed and
    $options["In review"] and $options.Done) then
  $project.items.nodes[] |
  select(.isArchived == false and .content.repository.nameWithOwner == $repo) |
  select(.fieldValueByName.name != "Blocked") |
  (.content | target) as $next |
  select(.fieldValueByName.name != $next) |
  [$project.id, .id, $project.field.id, $options[$next]] | @tsv
else error("Expected a project with Ready, Claimed, In review and Done statuses") end
