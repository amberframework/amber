# 0014. Select CI checks from both the branch and the tested merge

Date: 2026-12-12. Pull request: (this pull request). Issue: None (maintainer CI rollout).

## What was chosen

Only same-repository pull requests targeting `v2-dev` can skip work in `ci.yml`.
Forks, missing repository identities, pushes, tags, dispatches, release
branches, other targets and uncertain inputs run every check.
Workflow concurrency groups use the workflow name and PR number. Each other
run gets its own run ID. The contributor status exchange keeps its existing
event handling.

## Why

A branch edit can land under another path after a rename on the base branch.
The selector combines the branch diff with the tested merge diff, treating
renames as a deletion and an addition. Both diffs must be nonempty.
Both diffs start from the base branch tip the job fetches, never from
`pull_request.base.sha`, which a reopen or a rerun leaves at the base of the
last push (#1971). The 10,000-path bound follows [Beryl's selector](https://github.com/amberframework/beryl/blob/a39c79e5d80c1527f0ed9a936c02e48e05e90e3d/scripts/ci_changes.rb).
An incomplete result or a failed selection runs all compute jobs.

## Evidence

Run `ruby scripts/ci_changes_test.rb` for the merge fixture, output checks
and job names. Run `ruby scripts/ci_changes.rb paths PATH...` to inspect
the union of checks for a change. The version-reference workflow runs
independently. The contributor workflows keep their own triggers.

| Input | Compute checks in ci.yml |
|---|---|
| Ordinary Markdown under docs, brand images, CHANGELOG.md | None |
| README and the documents read by the beta contract or guide specs | Stock and alpha specs |
| Specs, helpers and fixtures | Stock and alpha specs, Mica regex scan |
| Framework files under src/amber/ | Stock and alpha specs, linkage, Mica regex scan |
| Linkage programs | Stock and alpha formatting and specs, linkage |
| Individual linkage, regex or Minecart shell script | Its corresponding check |
| Manifest, lockfile, workflows and unknown paths | All |

The exact input list lives in `scripts/ci_changes.rb`. The tests check it
against the beta contract and documentation specs. The explicit Linux,
macOS and minimum-version jobs share steps via YAML anchors to retain each
check name when skipped.

## Rejected

A blanket documentation exemption would skip checks that read the README,
installation instructions and guide examples. A single branch-based group
can displace a pending push even when cancellation is disabled.

## What would change it

Add consumers to the map and their regression tests when a check starts
reading new paths. Keep unclassified inputs on the full suite.
