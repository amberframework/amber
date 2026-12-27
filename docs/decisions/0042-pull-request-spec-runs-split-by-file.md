# 0042. Pull-request spec runs are split by file

Date: 2026-12-15. Pull request: #2090. Issue: #2089.

## What was chosen

On a pull request, the Crystal 1.22.1 spec job runs as three parts
(`Crystal 1.22.1 on ubuntu-24.04, part 1 of 3` and so on) and the crystal-alpha
job as two. The
`changes` job splits the spec files with `scripts/ci_spec_parts.rb`: the
heaviest file goes to the lightest part, by the per-file seconds recorded in
`scripts/ci_spec_times.json`. The job's other steps (beta contract, orphaned
HTTP/2 reads, h2spec, format check) are weighed the same way and run in one
part each. The slot leak fuzz file is the one exception (#2463). The first two
parts divide its examples with complementary tag exclusions. One runs
the several-writer case, the other runs the remaining cases. Both use
one random seed from the planner per compiler. Each stream keeps its
original offset. The planner accounts for both shares before distributing
the other files. The selector checks the list of groups as well as the
file inventory.

The planner fails the `changes` job when an ordinary spec file would run in
no part or in two, or when a part would get no file (an empty file list runs
the whole suite). A file with no recorded time weighs the median recorded
time.

Every other event (pushes to `v2-dev`, `release/**` and tags, manual runs)
runs each job whole, under its old name, with no file list, so `crystal spec`
reads `spec/**/*_spec.cr` itself. A failed planner on a pull request does the
same.

Coverage (#2469) keeps the four ordered groups. Each runner builds
two smaller programs in sequence to limit compiler memory. Each build uses
a single LLVM module and more frequent collection (divisor 10, one marker).
The tests inherit the usual collector settings. The half containing the
slot fuzz runs twice, selecting the heavier tag in its own job and its
complement in the original job. Both use the same revision seed. Dropping
`--debug` lost 24 measured lines in the third group (run 52055712356).
The final job checks the floor once, counting a line as covered when any
part hit it.

To keep a pull request within the org's shared runners:

- `Crystal 1.20.0 on ubuntu-24.04` (the floor in `shard.yml`) and the Linux
  no-PCRE2, no-OpenSSL, no-libz linkage check run on pushes and releases, not
  on pull requests.
- The `macOS` summary check is skipped on pull requests, which never run macOS
  ([decision 0040](0040-macos-jobs-run-at-release-time-only.md)).
- On Linux 1.22.1 the HTTP/2 four-worker run happens once, as the first
  command of the orphaned-read step, instead of twice.
- crystal-alpha runs the same four-worker command (`spec/amber/http2` and
  `connection_limit_spec.cr` with `-Dpreview_mt -Dexecution_context`,
  `CRYSTAL_WORKERS=4`) as its own `http2-mt` step, which the planner places
  in one of its two parts like any other step (#2120). It weighs 247 seconds
  in `scripts/ci_spec_times.json`, its time in pull request #2130's CI run
  (job 153103963767); `refresh` records spec files only, so a step's weight
  is updated by hand.
- crystal-alpha's compiler build is cached (`actions/cache`), keyed by the
  fork's commit, tree, build image digest and make flags. A cache hit skips
  the 12-minute build; the version check after it still runs.

A failing part does not cancel its sibling parts (`fail-fast: false`): a run
shows every failing file at once, at the cost of the remaining parts' minutes
when a part fails early.

Every spec job has a `timeout-minutes` of about twice its measured time:
Crystal 1.22.1 whole 60 and a part 25, crystal-alpha whole 60 and a part 45
(a part rebuilds the compiler on a cache miss), Crystal 1.20.0 30, macOS 45.
Without it GitHub's 360-minute default applies: on 2026-12-15 a 1.20.0 job
(run 49615311010) and a crystal-alpha job (run 49632999871) on `v2-dev` pushes
hung for more than 3 hours each, holding a shared runner until canceled.

On 2026-12-19, the Crystal 1.22.0 floor job moved from 30 to 60 minutes
(#2324), matching the 1.22.1 whole suite. This supersedes the 30-minute
limit above, which was based on a 15-minute run on 1.20.0. Of eight
`v2-dev` pushes, four floor jobs finished in 28:12 to 29:33 and four hit
the 30-minute limit during the four-worker HTTP/2 step. That step took
at most 5:47 when it finished, so its 14-minute limit stays in place.

Runs share concurrency groups. A newer pull-request head cancels the older
head's run, as before. Pushes to `v2-dev` now share one group that never
cancels a running run: the run in progress finishes, and GitHub keeps only
the newest queued push, dropping the ones between. Every finished `v2-dev`
run still tests a real merged head, and the newest head contains every
skipped one. Tags, `release/**` branches and manual runs keep a group of their
own and are never dropped: there is no separate release workflow, and the
release checklist's run on the release commit is the full suite on every
toolchain, macOS included. A break that a dropped push would have shown first
is found on the next finished run, which names a range of merges instead of
one.

No GitHub required status check names these jobs (the `agentc-baseline`
ruleset has none), and `agent-merge` judges every check on the head, so the
new part names need no other change.

## Why

amberframework is on GitHub's free plan: 20 concurrent Linux jobs for the
whole org. With about 8 pull requests in flight, each job queued 6 to 10
minutes, and the contributor-process gates queued behind them. A pull request
took 30 to 45 minutes and held about 81 billed job-minutes. Splitting the
suite shortens wall time; caching the fork's build, dropping the duplicate
HTTP/2 run and moving 1.20.0 and linkage to pushes lower job-minutes, so the
split does not cost the other pull requests runner time.

## Trade-off

A change that breaks only on Crystal 1.20.0, or only the linkage of the
minimal JSON app, is found on the `v2-dev` push after it merges, not before.
Review rule `stdlib-parser-version-drift` asks for a spec on each side of a
version branch; the older side now runs in CI only after the merge. Run
`crystal spec` on 1.20.0 locally, or start the workflow by hand on the branch
(`gh workflow run ci.yml --ref <branch>`, which also runs macOS), when a pull
request adds a `compare_versions(Crystal::VERSION` branch or touches
`scripts/linkage/`.

## Evidence

In [coverage run 52036191991](https://github.com/amberframework/amber/actions/runs/52036191991)
the groups took about 631, 455, 234 and 1,157 seconds. Four parallel
jobs would still leave the last group alone longer than the whole
[1,139-second CI run](https://github.com/amberframework/amber/actions/runs/52041225925).
Run the Coverage workflow with the serial option on the same revision to
compare JUnit lists, Cobertura lines and runner time.

Before: this pull request's first push (head 67575a1c, the parent's jobs plus
JUnit output), CI run 49650888111. After: the rebased head 5cc7e5bd, CI run 49662308003, with the crystal-alpha build cache
warm (saved by the run before it).

| | Before | After |
|---|---|---|
| Jobs that ran | 8 (1 of them, the Minecart lock check, only because `ci.yml` changed) | 8 (the same lock check; 6 spec parts) |
| Job-minutes, sum of job run times | 77.7 | 53.0 |
| Billed minutes (each job rounded up) | 81 | 57 |
| Wall time, run created to last job done | 42.4 min | 19.5 min (12.4 of it the longest part; jobs waited 3 to 8 minutes for a runner) |
| Longest job | crystal-alpha 32.9 min (12.2 building the compiler) | crystal-alpha part 2 of 2, 12.4 min; 1.22.1 part 1 (the fuzz file) 10.2 min |

Per-file times (`scripts/ci_spec_times.json`), from the same run: Crystal
1.22.1 401 files, 1,094 s of examples, the fuzz file 541 s; crystal-alpha 401
files, 1,071 s, the fuzz file 539 s. The plan (`ruby scripts/ci_spec_parts.rb
show`): 1.22.1 parts of 541, 427 and 427 recorded seconds (the fuzz file alone;
the orphaned-read step, 273 s, in part 2); crystal-alpha parts of 551 and 551.
Each part adds about 1.5 minutes of compile and about 1 minute of setup.

A pull request that leaves the lock check out now runs 7 Linux jobs (the
selector, the regex check and five spec parts) where it ran 7 before (with
1.20.0, linkage and the `macOS` summary), and about 52 job-minutes where it
ran about 77. With no queue its wall time is the selector plus the longest
part, about 13 minutes; each runner wait the org's 20-job limit adds comes on
top, once, since the parts start side by side.

Refresh the times from a run's `spec-timings-*` artifacts:
`ruby scripts/ci_spec_parts.rb refresh crystal-1.22.1 junit.xml` (and
`crystal-alpha`), then `ruby scripts/ci_spec_parts.rb show crystal-1.22.1`.
Run `ruby scripts/ci_spec_parts_test.rb` and `ruby scripts/ci_changes_test.rb`
for every case. The first command includes `scripts/slot_parts_test.rb`,
which checks the groups, shared seed and malformed plans.

## Rejected

- More parts: `request_slot_leak_fuzz_spec.cr` alone takes about 9 minutes
  (541 s on 1.22.1, 539 s on crystal-alpha), so a part can not finish sooner
  than that; more parts only add setup and compile time and jobs beyond the
  eight per pull request the shared runners allow. Two parts on 1.22.1 would
  put 968 s beside the fuzz file's 541 s; three on crystal-alpha would leave
  two parts of 281 s each beside it.
- A summary job per toolchain under the old name: nothing reads the name, and
  each summary would wait for its own runner after the parts finish.
- Canceling a running `v2-dev` run when a newer push arrives: under a steady
  stream of merges no `v2-dev` run would finish, and Crystal 1.20.0 and
  linkage now run only there.
- Keeping every `v2-dev` push run: pushes queued behind each other and held
  shared runners for heads that a newer run tests anyway.
- Building crystal-alpha once per run and passing it to the parts as an
  artifact: the build job would add a serial job and its queue wait.

## What would change it

A paid plan or our own Linux runners: 1.20.0 and linkage come back to pull
requests. A suite whose slowest file outgrows a third of the total: four parts,
or a faster `request_slot_leak_fuzz_spec.cr`.
