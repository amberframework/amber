# 0040. macOS jobs run at release time only

Date: 2026-12-14, revised 2026-12-15. Pull requests: #1970, #2049 and
#2052. Issue: #1969.

## What was chosen

`test-macos` and `linkage-macos` run on three events only: a tag push, a push
to a `release/**` branch, and a manual run (`workflow_dispatch`). Every pull
request, from this repository or a fork, and every push to `v2-dev` skips
them, whatever the change holds, platform code included. The selector
(`scripts/ci_changes.rb`) decides `macos` from the event alone; changed paths
still choose the spec, linkage, regex and lock groups as before
([decision 0014](0014-select-ci-checks-from-both-diffs.md)). Each macOS job also carries the same three-event condition, so a failed
selection on a pull request or a `v2-dev` push runs every Linux job and no
macOS job. One
`macOS` check passes when each macOS job passed or was skipped.

Step 2 of the release checklist (`docs/RELEASE_CHECKLIST.md`) is a macOS run
on the release commit. That run is the first macOS run of every change since
the last release, including the contributor-process programs: their specs
under `spec/scripts/contributing` run in the macOS spec job, so a macOS-only
break there also shows first at release time.

## Why

GitHub's hosted macOS runners are scarce: queued macOS jobs wait an hour or
more and are dropped when no runner frees up, which held the whole merge queue
behind them. Three Linux jobs already prove the platform-independent change
that most pull requests make. The first revision (#1970) still ran macOS for
platform-specific pull requests; on 2026-12-15 the maintainer moved all macOS
work to release time until our own macOS test machines run it.

## Evidence

Over the last 150 completed `CI` runs (fetched 2026-12-14 with
`gh api repos/amberframework/amber/actions/workflows/ci.yml/runs`):

| Job | Ran | Never got a runner | Wait for a runner, median / 90th percentile | Run time, median |
|---|---|---|---|---|
| Crystal 1.22.1 on macos-15 | 96 | 54 | 11.3 / 68.9 minutes | 22.2 minutes |
| linkage on macos-15 | 90 | 57 | 12.3 / 76.2 minutes | 2.4 minutes |
| Crystal 1.22.1 on ubuntu-24.04 | 136 | 14 | 0.1 / 11.7 minutes | 2.7 minutes |

Of the 24 Crystal files under `src/` and `spec/` that hold platform code
today, none is a mail, crypto, codec or HTTP message file. Run
`ruby scripts/ci_changes_test.rb` for every case.

## Rejected

- Our own macOS runner for this repository: it is a separate decision for the
  maintainer, because the repository is public. It is the planned way to bring
  macOS back to pull requests.
- macOS for platform-specific pull requests only (the first revision): the
  queue still stalled on the pull requests that touched platform code.

## What would change it

Our own macOS test machines taking the macOS jobs: pull requests that change
platform code can then run macOS again, selected by the content check the
first revision used (#1970 holds it).
