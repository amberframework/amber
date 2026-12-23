# 0002. A claim lapses after 7 quiet days and 7 more days after a public question

Date: 2026-12-08. Pull request: the one that adds `scripts/contributing/claim_rules.cr`. Issue: None (the project lead's request of 2026-12-08 to automate the contributor process).

## What was chosen
A claim is the issue's assignee plus the `claimed` label, set by a `/claim` comment. Once a day, for each holder of an open `claimed` issue: when 7 days pass with no comment from the holder on the issue and no update to a pull request of theirs that links it (counted from the claim), a workflow comments on the issue asking whether they are still working on it. When 7 more days pass after that question with no such activity, it unassigns them, removes the label if nobody else holds the issue, and says so on the issue. The values live in `Contributing::ClaimRules` (`DAYS_BEFORE_THE_QUESTION = 7`, `DAYS_AFTER_THE_QUESTION = 7`).

## Why
CONTRIBUTING already stated this rule for maintainers to apply by hand. A claim that never lapses blocks the issue for everyone; one that lapses without warning takes work away from someone in the middle of it. Asking in public first, and only then releasing, keeps both promises, and the workflow applies the rule the same way to everyone. Only the workflow's own question comment starts the second period, so nobody can start it by pasting the question's marker.

## Evidence
- The rule as written in `.github/CONTRIBUTING.md`, "Claiming and releasing work", since the contributor guide landed.
- Unverified: whether 7 and 7 days suit Amber's contributors. No claim has gone through the workflow yet.

## Rejected
- Releasing after one fixed period with no question: takes work from someone who is active but quiet on GitHub.
- Counting commits on any branch as activity: a branch is not tied to the issue until a pull request links it, and reading every fork is not possible with the workflow's token.

## What would change it
Claims released while their holders were still working (a holder saying so on the issue after the release), or claims routinely asked about and answered "yes" again and again; either is a sign the periods are too short.
