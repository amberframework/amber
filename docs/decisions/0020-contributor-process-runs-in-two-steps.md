# 0020. Pull request events reach the contributor process in two steps, and the privileged step judges again

Date: 2026-12-10. Pull request: the one that adds `.github/workflows/contributor-process-pull-request.yml`. Issue: None (the project lead's approval of 2026-12-10 to move off `pull_request_target`).

Numbered 0005 until it was renumbered for #2020, since other records shared that number. Its old file name was `0005-contributor-process-runs-in-two-steps.md`.

## What was chosen
Replaces the trigger part of [0001](0001-contributor-process-statuses-are-set-from-v2-dev.md): `pull_request_target` is gone.

1. Step one, `.github/workflows/contributor-process-pull-request.yml`, runs on `pull_request` (opened, edited, synchronize, reopened, ready_for_review; a title-only edit is skipped) with a read-only token. It checks out `v2-dev`, builds the program, runs `check-gates --dry-run --record-to`, and uploads one artifact, `contributor-process-results`, holding `results.json`: the pull request number, the head SHA, the event action, and each status's context, state and description.
2. Step two, the `set-statuses-from-pull-request-run` job of `.github/workflows/contributor-process.yml`, runs on `workflow_run` (completed) from `v2-dev`, only for a successful `pull_request` run of that exact file. Its token holds `actions: read`, `contents: read`, `issues: write`, `pull-requests: read` and `statuses: write`. It downloads the artifact as data (at most `MAXIMUM_ARTIFACT_BYTES`, 65,536 bytes zipped; one named file, cut at 4,097 bytes), and `CheckRecordedResultsBelongToRun` refuses it unless: the run's event is `pull_request`; the record is 1 to 4,096 bytes of JSON with exactly the known keys; the number is positive; the head is a full lowercase SHA equal to the run's `head_sha`; the action is one of the five above; each status name is one of the five contexts, once; each state is pending, success or failure; each description is at most 140 characters with no control character; the pull request is among those GitHub links to the run (when it links any), and its head repository and branch are the run's. Then v2-dev's program judges the pull request again and sets those statuses; when the record says `opened`, it greets a first-time contributor.
3. The `issues` and `issue_comment` jobs (greeting issues, `/claim`, `/release`, `/recheck`, pre-review results, approvals) and the daily sweep are unchanged.

## Why
- Since 2026-12-02 GitHub blocks `pull_request_target` in public repositories that set no Actions event policy. Every one of the 33 `pull_request_target` runs of this workflow ended in `startup_failure`, so pull requests got no statuses on a push.
- `workflow_run` runs the default branch's copy of the workflow with a token that can write, and GitHub does not block it by default. It cannot see the pull request directly, so step one hands it the pull request's number.
- GitHub's guidance is that a `workflow_run` workflow "should treat artifacts uploaded by other workflows as untrusted data". A `pull_request` run uses the pull request's own copy of step one's file, so a pull request can upload any record it likes, under the same workflow name. Copying its statuses would let a pull request paint its own checks green. So the record only says which pull request and head to judge and whether it was just opened; every status set comes from v2-dev's code. Each field is still checked, so a malformed or misdirected record stops the run before any write.
- Re-judging costs one more run's API reads per push (about 6 to 10 requests for a pull request that closes one issue, counted from the code), within the 1,000-an-hour allowance.

## Evidence
- The startup failures, the policy message and the empty event-policy lists: the investigation of 2026-12-10 (run 48548579051 on #1695; `GET /repos/amberframework/amber/actions/policies` answered `{"total_count":0}`).
- GitHub, Securely using pull_request_target (https://docs.github.com/en/actions/reference/security/securely-using-pull_request_target), read 2026-12-10: the default policy targets `pull_request_target` only; `workflow_run` should treat artifacts from other workflows as untrusted data.
- A real `pull_request` run's `path` reads `.github/workflows/ci.yml`, with no ref suffix (`GET /repos/amberframework/amber/actions/runs?event=pull_request`, run 48579924913, 2026-12-10).
- This repository's fork policy is `first_time_contributors` (`GET /repos/amberframework/amber/actions/permissions/fork-pr-contributor-approval`, 2026-12-10).
- The specs: `spec/scripts/contributing/check_recorded_results_belong_to_run_spec.cr` and `set_statuses_from_recorded_run_spec.cr`.

## Rejected
- An Actions event policy that allows `pull_request_target` again: it reverses a default GitHub chose for public repositories, and GitHub could tighten it further.
- Setting the statuses the record holds after checking its fields: a pull request controls that record, so a field check cannot tell an earned green from a forged one.
- `actions/download-artifact`: it unpacks every path in the archive; `gh api` and `unzip -p` read one named member as a stream.
- Building the pull request's own program in step one: the record is untrusted either way, and v2-dev's program keeps the preview in step one's log the same as the statuses step two sets.

## What would change it
GitHub allowing a pull request event to write commit statuses on a pull request from a fork without an event policy, or an event policy for `pull_request_target` becoming the project's choice. A new record would then decide whether to return to one step.

The cost of this design: a first-time contributor's pull request from a fork gets no statuses until a maintainer approves its workflow runs, because GitHub holds `pull_request` runs for them under the repository's fork policy. And GitHub runs no `pull_request` workflow while a pull request has a merge conflict (`pull_request_target` did run), so a push to a conflicted pull request sets no statuses until the conflict is resolved or someone comments `/recheck`.
