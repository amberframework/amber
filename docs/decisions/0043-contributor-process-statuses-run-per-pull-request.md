Replaced by 0053 for the claims queue only; the per-pull-request status groups below still stand.

# 0043. Contributor-process status runs queue per pull request

Date: 2026-12-15. Pull request: the one that closes #2094. Issue: #2094.

## What was chosen
The two jobs of `.github/workflows/contributor-process.yml` that set statuses, `check-gates` (a comment) and `set-statuses-from-pull-request-run` (a finished pull request run), share one concurrency group per pull request instead of one for the whole repository:

`contributor-process-statuses-${{ github.event.issue.number || github.event.workflow_run.pull_requests[0].number || format('{0}:{1}', github.event.workflow_run.head_repository.full_name, github.event.workflow_run.head_branch) }}`

Within a group the runs still queue in order (`queue: max`) and none is canceled (`cancel-in-progress: false`). A comment on pull request 2080 and a run GitHub links to pull request 2080 both use `contributor-process-statuses-2080`. A run from a fork, which GitHub links to no pull request, uses its head repository and branch. The claims jobs keep their one repository-wide queue (`contributor-process-claims`), and the project job keeps its group.

## Why
- Before, both status jobs shared one repository-wide queue. On 2026-12-15 at 21:45Z, 48 runs of the workflow were waiting (45 pending, 3 queued), and a `/recheck` took 20 to 42 minutes to reach the author-gate status.
- Pull requests do not share statuses, so two pull requests have nothing to serialize. A queue per pull request means a pull request waits only for its own earlier runs, a minute or two each.
- Within one pull request the runs stay in order and run to the end. A comment run and a recorded run can both write to the same head, and the later one must not be overtaken by an earlier one that read older comments. And only the run recorded for `opened` greets a first-time contributor, so canceling it would drop the greeting.
- The claims queue stays repository-wide. The daily `sweep-claims` writes to every claimed issue, so it must not run beside a `/claim` or `/release` on one of them, and every claim comment needs its reply. Claims come a few a day, so the queue stays short.

## Evidence
- The waiting count and the latencies: `gh run list --workflow contributor-process.yml` and the author-gate status times after each `/recheck` on #2025, #2030, #2080 and #2081 (the pull request for #2094 quotes them, and #2094 gets the times after this change).
- `spec/scripts/contributing/contributor_workflows_spec.cr`, "the status group key, evaluated from each status job's own group line": it reads each job's group from the workflow and evaluates it for a comment, a linked run, another pull request and a fork's run; an expression form it does not know fails the spec. GitHub's own evaluation shows in the group names of the runs after the merge.

## Rejected
- `cancel-in-progress: true` per pull request: it would fold a comment burst into one run, but a newer run can cancel the `opened` run that greets a first-time contributor, and a canceled run can leave statuses that the run replacing it does not reset when that run refuses its record.
- Keying by head SHA: a comment event carries no head SHA, so a comment and a push run for the same pull request would never share a group.
- A per-issue claims group: the sweep touches every claimed issue, so it would need every issue's group at once.

## What would change it
GitHub linking fork `workflow_run` events to their pull request (then the fallback key goes away), comment bursts on one pull request growing long enough to matter (then the greeting moves to its own job and the status runs may cancel), or claims becoming frequent enough that their queue delays replies.

The cost: for a fork's pull request, a comment run and a push run use different groups and can run at the same time; both judge the live head, so the one that finishes last stands.
