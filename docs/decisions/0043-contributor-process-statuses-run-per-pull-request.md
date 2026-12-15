# 0043. Contributor-process status runs queue per pull request, and a newer run for a pull request cancels the older one

Date: 2026-12-15. Pull request: the one that closes #2094. Issue: #2094.

## What was chosen
The two jobs of `.github/workflows/contributor-process.yml` that set statuses, `check-gates` (a comment) and `set-statuses-from-pull-request-run` (a finished pull request run), share one concurrency group per pull request:

`contributor-process-statuses-${{ github.event.issue.number || github.event.workflow_run.pull_requests[0].number || format('{0}:{1}', github.event.workflow_run.head_repository.full_name, github.event.workflow_run.head_branch) }}`

with `cancel-in-progress: true`. A comment on pull request 2080 and a run GitHub links to pull request 2080 both use `contributor-process-statuses-2080`. A run from a fork, which GitHub links to no pull request, uses its head repository and branch. The claims jobs keep their one repository-wide queue (`contributor-process-claims`, `queue: max`, never canceled), and the project job keeps its group.

## Why
- Before, both status jobs shared one repository-wide group with `queue: max` and `cancel-in-progress: false`. On 2026-12-15 at 21:45Z, 45 runs were pending, and a `/recheck` took 20 to 42 minutes to reach the author-gate status.
- Pull requests do not share statuses, so two pull requests have nothing to serialize.
- Within one pull request, every run reads the live head, description and comments and sets all five statuses. The newest run's answer is the one wanted, so an older run (pending or running) is canceled instead of finished. A run canceled partway can leave some statuses from its own reading; the run that canceled it sets all five again when it finishes. A comment burst (a pre-review result, then `/recheck`, then `Approved:`) now costs one finished run, not three.
- The claims queue stays repository-wide. The daily `sweep-claims` writes to every claimed issue, so it must not run beside a `/claim` or `/release` on one of them; and every claim comment needs its reply, so none is canceled. Claims come a few a day, so the queue stays short.

## Evidence
- The pending count and the latencies: `gh run list --workflow contributor-process.yml` and the author-gate status times after each `/recheck` on #2025, #2030, #2080 and #2081 (the pull request for #2094 quotes them, with the times after this change).
- `spec/scripts/contributing/contributor_workflows_spec.cr`, "the status group key": a comment and a linked run share a group, two pull requests get two, a fork's run falls back to repository and branch. The spec evaluates its own copy of the expression, tied to the workflow text by an exact string match; GitHub's own evaluation shows in the group names of the runs after the merge (the Actions run page names the group a job waited on).

## Rejected
- Keeping `cancel-in-progress: false` with per-pull-request groups: an older run would still finish and could write after a newer one started, and a burst still costs one run per comment.
- Keying by head SHA: a comment event carries no head SHA, so a comment and a push run for the same pull request would never share a group.
- A per-issue claims group: the sweep touches every claimed issue, so it would need every issue's group at once.

## What would change it
GitHub linking fork `workflow_run` events to their pull request (then the fallback key goes away), or claims becoming frequent enough that their queue delays replies (then the sweep moves to its own group and claims key by issue).

The cost: for a fork's pull request, a comment run and a push run use different groups and can run at the same time; both judge the live head, so the one that finishes last stands.
