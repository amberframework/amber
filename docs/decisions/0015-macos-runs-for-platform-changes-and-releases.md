# 0015. macOS jobs run for platform-specific changes and at release time

Date: 2026-12-14. Pull request: #1970. Issue: #1969.

## What was chosen

`test-macos` and `linkage-macos` run on a same-repository pull request into
`v2-dev` only when the change is platform-specific: a Crystal file that holds
an OS or architecture flag, `lib`, `fun`, `@[Link]` or `LibC` at the merge base,
the head or the tested merge; C, Objective-C, Swift or assembly source; the
linkage check and its programs; and every path that already runs all checks
(workflows, the selector, `shard.yml`, `shard.lock`, unclassified paths).
Pushes to `v2-dev` skip macOS. Tags, `release/**` branches, manual runs, fork
pull requests and any selection that fails run both macOS jobs. One `macOS`
check passes when each macOS job passed or was skipped.
Paths that hold no platform code never select macOS, even when they run
every other check: everything under `docs/`, Markdown anywhere, `RELEASE_NOTES_*`
and the contributor-process programs under `scripts/contributing/`, which run
on Linux in CI.

## Why

GitHub's hosted macOS runners are scarce, and the platform-independent change
that most pull requests make is already proven by three Linux jobs. The
content check finds platform code wherever it sits, so the path list stays
short. Reading the file at both ends catches a flag that is added or removed.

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
  maintainer, because the repository is public.
- A path list alone: platform code sits in ordinary `src/amber/server/` files
  beside platform-independent ones.

## What would change it

A macOS-only failure found at release time that a pull request could have
caught: add the path or the pattern that would have selected it, with a test.
