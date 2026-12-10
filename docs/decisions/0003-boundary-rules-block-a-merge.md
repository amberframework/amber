# 0003. The boundary review rules block a merge from rules version 8

Date: 2026-12-09. Pull request: #1634. Issue: None (the project lead's ruling of 2026-12-09).

## What was chosen
Six rules in `docs/contributing/review_rules.yml` switch from `enforced_from: advisory` to
`enforced_from: enforced` at rules version 8: `amber-review/boundary-smallest-valid`,
`amber-review/boundary-largest-valid`, `amber-review/boundary-below-smallest`,
`amber-review/boundary-above-largest`, `amber-review/specific-error-asserted` and
`amber-review/operation-breaking-boundaries-first`. Every new or changed behavior carries a
boundary table in its pull request; where an RFC or other published standard governs an
input, the table takes its limits from that standard and names the section.

## Why
The project lead ruled on 2026-12-09 that boundary tests are required now, as the standard
for code written by AI agents: smallest valid, largest valid, one step outside each, with
the exact error asserted. Advisory rules never change a verdict, so until they are enforced
a pull request with no boundary tests can still be APPROVED.

## Evidence
`spec/scripts/contributing/review_rules_boundary_enforcement_spec.cr` fails on the parent
commit (each rule reads `enforced_from is "advisory"`, and the top-level `rules_version` is 7)
and passes on this branch.

## Rejected
- Waiting "one release after the rules land", as the rules said before: the ruling replaces
  that switch date.
- Enforcing `amber-review/each-field-fails-alone` in the same change: it concerns how
  failure specs are split across fields, not the edges of one input, so it keeps its own
  switch date.

## What would change it
A ruling from the project lead that returns these rules to advisory, or a release in which
enforcement blocks pull requests whose inputs have no meaningful bound and the `no lower
bound` and `no upper bound` exceptions do not cover them.
