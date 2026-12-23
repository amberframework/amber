# 0022. Share the contributor program and keep policy in the calling repository

Date: 2026-12-12. Pull request: #1888. Issue: #1885.

Numbered 0014 until it was renumbered for #2020, since other records shared that number. Its old file name was `0014-share-the-contributor-process.md`.

## What was chosen

Each caller pins both workflows to the same Amber commit. The workflows build that revision of the program and read policy from the caller's default branch. Issue linkage and ownership always apply. Callers opt into additional review checks and project updates.

## Why

A fix to claim handling should reach each project with a pin update. A repository with its own maintainers needs to decide who may approve work there. Amber keeps its existing review policy and the two steps in [decision 0020](0020-contributor-process-runs-in-two-steps.md).

## Evidence

On the parent, running `check-gates --dry-run` from an empty directory stops at the missing pull request template. Running `respond-to-comment --dry-run` there stops at the missing maintainer list. Both results are unverified locally until the contributor self-test runs on this change.

[GitHub's workflow identity fields](https://docs.github.com/en/actions/reference/workflows-and-actions/contexts#example-usage-of-job-context-workflow-identity) identify the called revision separately from the caller.

## Rejected

- Copying the program into each repository requires repeating each fix.
- Using Amber's policy files everywhere gives Amber's maintainers authority in unrelated repositories.
- Accepting the recorded verdict would let a pull request judge itself.

## What would change it

Revisit the two steps if GitHub provides a trusted pull request trigger with the same coverage for forks and a way to isolate the writer from proposed code.
