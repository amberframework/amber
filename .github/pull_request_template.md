<!-- Follow the skills in .claude/skills/ (https://github.com/amberframework/amber/blob/v2-dev/.claude/skills/README.md): take-work before code, prepare-pull-request and pre-review before review. Keep every heading. Write "None" under a heading that has nothing. The status contributor-process/description tells you which section is still empty; contributor-process/issue-linked and issue-claimed read the Issue section. A person decides the merge. -->

## Issue
Closes #<!-- number -->. <!-- An issue you claimed with /claim. For an issue with several items, name the items this closes. When no issue applies (a typo, a broken link), replace this line with: No issue: <why, in a few words> -->

## What
<!-- One to three sentences naming the types, methods, pipes or settings this changes. -->

## Why
<!-- The problem and its evidence (failing spec, measurement, report), readable without opening the issue. -->

## Scope
<!-- Start with one of: docs-only / test-only / no behavior change / refactor (method bodies change, behavior does not) / additive / changes behavior in <named area> / security-sensitive (see SECURITY.md). Once the description check arrives (a follow-up pull request), CI fails docs-only, test-only and no behavior change when code inside a method under src/ changes. -->

## Files in reading order
<!-- The file that explains the shape first, related files together, one line each: `path`: what changed. Every changed file appears here. -->

## How to verify
**Before:** <!-- what happened on the parent commit -->
**After:** <!-- what happens now, and the command or spec that shows it -->

## Testing
<!-- Each new or changed spec and what it covers. A deleted or loosened spec: the reason and its same-layer replacement. -->

**Fails on the parent** (output from the parent commit, then the branch):
```text
parent: 
branch: 
```

**Boundary guards** (new examples that pass on the parent on purpose; once the fail-on-parent check arrives in a follow-up pull request, CI fails any other new example that passes on the parent):
<!-- One line each: - `spec/path_spec.cr:LINE` boundary guard: why it already passed. Write "None" when there are none. -->

**Boundaries** (required for every new or changed behavior; a missing table or row blocks the merge):
<!-- One row per input the change accepts. Each edge cell names its spec as `path:line`; the last cell gives one step below the smallest and one step above the largest, each with the exact error class and message the spec asserts. Where an RFC or other published standard governs the input, take the limits from it and name it in Source, for example "RFC 9110 section 5.4"; otherwise write the code or setting that sets the limit. For an input with no upper or lower bound, write "no upper bound: <reason>" or "no lower bound: <reason>" in that column. A change with no input (docs only, no behavior change) writes "None" and says so under Scope. -->

| Input | Valid range | Source of the limit | Smallest valid | Largest valid | One step outside each, and the exact error asserted |
|---|---|---|---|---|---|
|  |  |  |  |  |  |

## API changes and upgrade notes
<!-- Each public method, setting or default that changed, and what an app must do on upgrade. -->

## Decision records
<!-- Links to docs/decisions/ records this change adds or follows. -->

## Checklist
- [ ] I read the issue, its comments and linked pull requests again just before opening this
- [ ] New public methods have doc comments and full type signatures
- [ ] `crystal spec` and `crystal tool format --check` pass in CI on this pull request
- [ ] Dependency changes are pinned to an exact version and shard.lock carries the checksum
- [ ] No debug output, secrets or unrelated files
- [ ] Results that ran only on my machine are labeled unverified

## Rules version applied
review_rules.yml rules_version: <!-- number -->
