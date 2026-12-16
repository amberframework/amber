# 0062. Pull requests type-check the library on the floor release in their own job

Date: 2026-12-16. Pull request: the one that closes #2179. Issue: #2179.

## What was chosen
- A new CI job, `floor-build` (`Crystal 1.20.0 builds the library on ubuntu-24.04`), runs on pull requests only. It installs Crystal 1.20.0 from the same sha256-verified tarball as `test-floor`, runs `shards install --frozen`, and runs `crystal build --no-codegen scripts/linkage/minimal_json_app.cr`. Its timeout is 15 minutes.
- The entry is the minimal JSON app the linkage check already builds. It requires `src/amber` whole and starts the server, so the build expands every top-level `{% if compare_versions(Crystal::VERSION, ...) %}` block and type-checks the server code the app reaches.
- `scripts/ci_changes.rb` selects the job through a new path group, `floor`: a change under `src/amber/` or `scripts/linkage/`, or any path the selector does not classify (`src/amber.cr`, `shard.yml`, `shard.lock`, the workflows), turns it on; a pull request that changes only docs or specs skips it. A failed or incomplete selection runs it, like every other group.
- `test-floor`, the full 1.20.0 spec run, stays on pushes and releases.

## Why
- Code inside `compare_versions(Crystal::VERSION, "1.22.0") < 0` blocks compiles only below 1.22. Every pull-request job runs 1.22.1 or crystal-alpha 1.22.3, so before this change a pull request that broke that code merged green and `test-floor` failed after the merge (found in the review of #2158).
- A build with `--no-codegen` skips code generation and linking, the slow part of a spec run. MEASURED_LINE
- A job of its own, rather than a step in an existing job: the pull-request spec jobs install 1.22.1 or build crystal-alpha, and a second compiler in one of them would lengthen the slowest part of the run; `changes` runs in a Ruby container with no Crystal.

## Evidence
- `scripts/ci_changes_test.rb`: `src/amber/router/router.cr` and `scripts/linkage/minimal_json_app.cr` select `floor`; `docs/rfc-map.md` and `spec/amber/amber_spec.cr` do not; the job's `if:` runs it on a pull request and on a failed selection, and never on a push, tag or manual run; the job uses `test-floor`'s tarball and hash and builds the minimal app.
- PROBE_LINES

## Rejected
- The full 1.20.0 spec run on pull requests: about 15 minutes of a shared Linux runner per pull request (decision 0042), for failures that are almost all compile errors.
- `crystal build --no-codegen src/amber.cr`: the library's entry file calls no server method, so method bodies inside the version blocks are not type-checked.
- A step in the `test` job's first part: it runs Crystal 1.22.1; installing 1.20.0 beside it lengthens the part the planner balances.

## What would change it
- Raising the floor in `shard.yml` to 1.22 or later removes the blocks below 1.22 and this job with them.
- A version block the minimal app does not reach: add a call to it from the app, or a second entry to this job.

## Cost
- One more Linux runner on each pull request that touches `src/` (about MINUTES minutes, measured on a cluster Mac; unverified on GitHub's runners).
- A version block reached only by code the minimal app does not call still waits for `test-floor` after the merge.
