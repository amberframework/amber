# 0053. Claims queue per issue, and a claim judges the holder's pull requests again

Date: 2026-12-16. Pull request: the one that closes #2124. Issue: #2124. Replaces the claims part of 0043-contributor-process-statuses-run-per-pull-request.md.

## What was chosen
- The `claim-or-release` job of `.github/workflows/contributor-process.yml` queues per issue: `contributor-process-claims-${{ github.event.issue.number }}`, in order (`queue: max`), never canceled.
- `sweep-claims` gets its own group, `contributor-process-claims-sweep`.
- After a `/claim` leaves its commenter holding the issue (newly assigned, or assigned already), the same job sets the contributor-process statuses again. It does this on each open pull request to `v2-dev` that the holder wrote and whose description closes that issue (`RejudgePullRequestsClosingIssue`).
- For that, the job also asks for `pull-requests: read` and `statuses: write`.

## Why
- A pull request judged before the claims job reached its author's `/claim` gets `issue-claimed` "#N is not claimed". Nothing set it again once the claim landed, so it stayed a failure until someone commented `/recheck`. On 2026-12-16 that held up #2107, #2109, #2110, #2112 and #2113.
- The claim landed late because every claim waited for every earlier claim in the repository. Runners were scarce that evening (a job with no concurrency group waited about 20 minutes for one). Each of the 30 queued claims waited its turn behind the others, so a claim posted at 23:52:45Z was recorded at 01:27:14Z.
- 0043 kept the queue repository-wide because claims were "a few a day". It named the condition that would change that: "claims becoming frequent enough that their queue delays replies". That happened.
- A queue per issue still runs two claims on the same issue in order, so the first `/claim` wins and the second gets "already claimed".
- Setting the statuses again from the claims job fixes the stale status at the moment the claim lands, however long the claim waited. It needs no new trigger: an assignment made with the workflow's own token starts no workflow, so an `issues: assigned` job would never run.

## Evidence
- Job timings from `gh api repos/amberframework/amber/actions/runs/<id>/jobs`:
  - Run 49678048852 ("Claim or release an issue" for #2013) was created at 23:52:49Z, started at 01:26:53Z and ran 24 s.
  - The 30 claim jobs created between 23:43Z and 01:29Z started one after another from 23:49Z to 01:34Z.
- #2107's last `issue-claimed` status was set at 01:26:47Z; #2013's assignment event is at 01:27:14Z.
- `spec/scripts/contributing/rejudge_pull_requests_closing_issue_spec.cr`: the holder's pull request that closes the issue gets `issue-claimed` `success`. A pull request that only refers to the issue, one by someone else, and one to another branch get no status.
- `spec/scripts/contributing/contributor_workflows_spec.cr`: the claims group evaluates to `contributor-process-claims-2013` for a comment on #2013 and to `-2014` for #2014. The sweep's group differs, and the job's permissions are exactly the four listed.

## Rejected
- Keeping one repository-wide claims queue and only setting the statuses again: the stale status would heal, but a burst of claims would still keep every claimer waiting for the whole queue.
- An `issues: assigned` job that judges linked pull requests: assignments made with `GITHUB_TOKEN` start no workflow, so it would miss every claim this workflow records.
- Making the gate report `pending` while a `/claim` waits: the status would still need a later run to turn green, which is the missing piece.
- Starting a `workflow_dispatch` run per pull request, so the status writes queue in the pull request's own group: it needs `actions: write` on a job that reacts to comments from anyone. The race it avoids is described below.

## What would change it
- Claim bursts on a single issue.
- GitHub starting workflows for assignments made with `GITHUB_TOKEN`; then an `issues: assigned` job could set the statuses again instead.
- A status run overwriting the claim's result in practice (see the cost below).

## Cost
- The sweep and a claim on the same issue can now run at the same time. The sweep reads the issue's timeline again just before it releases a claim (`RemindOrReleaseStaleClaims#still_expired?`), so a `/claim` posted before that read keeps the claim. A claim handled in the moment between that read and the release has two outcomes, both fixed by claiming again:
  - From the holder: the claims job answers "you already hold this issue" and may set the holder's pull request green, and then the sweep releases the claim. The next status run shows the release.
  - From someone else: the claims job refuses it ("already claimed"), where the old shared queue would have run it after the sweep's release and assigned them.
- The claims job writes statuses outside the pull request's own status group. A status run for the same pull request that read the issue before the assignment and finishes after the claims job sets its status again would write the old failure. That run lasts about 25 seconds, and the result is the state before this change: a `/recheck` fixes it. The same holds for two claims jobs on different issues that one pull request closes: the job that read the issue still unclaimed can write its failure last, and a `/recheck` fixes it.
