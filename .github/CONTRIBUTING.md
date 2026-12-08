# Contributing to Amber

Thank you for helping. Amber V2 work targets the `v2-dev` branch; Amber 1.x (`master`) takes only fixes that stop existing apps from compiling or running. Everyone, person or agent, follows the same steps below. Follow the [Code of Conduct](CODE_OF_CONDUCT.md).

Each step has a skill to follow, a Markdown file a person reads as a checklist and an agent loads as instructions:

| When | Skill to follow | File |
|---|---|---|
| Before you open an issue | file-issue | [`.claude/skills/file-issue/SKILL.md`](../.claude/skills/file-issue/SKILL.md) |
| Before you write code for an issue | take-work | [`.claude/skills/take-work/SKILL.md`](../.claude/skills/take-work/SKILL.md) |
| Before you ask for review | prepare-pull-request, then pre-review | [`.claude/skills/prepare-pull-request/SKILL.md`](../.claude/skills/prepare-pull-request/SKILL.md), [`.claude/skills/pre-review/SKILL.md`](../.claude/skills/pre-review/SKILL.md) |
| When you review a pull request | code-review, then re-review after each push | [`.claude/skills/code-review/SKILL.md`](../.claude/skills/code-review/SKILL.md), [`.claude/skills/re-review/SKILL.md`](../.claude/skills/re-review/SKILL.md) |

## Before you start

Questions and early feature ideas go to [GitHub Discussions](https://github.com/amberframework/amber/discussions); open an issue once there is a defect or an agreed change.

1. Every change starts from an issue. If none exists, open one in the shape below and wait for a maintainer to confirm it on the issue before opening a pull request. A typo or a broken link needs no issue: write `No issue: <why>` in the description.
2. Read the issue, every comment on it, and its Development panel (linked pull requests). Search open pull requests for `#N`: `gh pr list -R amberframework/amber --search "#N"`.
3. If someone has claimed it, or an open pull request already fixes it, pick another issue, or ask on the issue whether they want help.
4. Do steps 2 and 3 again just before you open your pull request. Two people fixing one bug wastes both their time.

## How work is stated

An issue nobody opens has failed, however accurate it is. An issue that someone with no history in the project can pick up is short, in this order:

1. **What is wrong**: the symptom a user would recognize, in two or three sentences. A bug adds steps to reproduce, the expected result, the actual result, and the Amber, Crystal and operating system versions.
2. **What we found**: a short list, each line with a file and line.
3. **The open question**, when there is one: in bold, on its own line, then one sentence on why it is the question.
4. **What done looks like**: checks a contributor can run, each a spec name or a command with its expected result. These checks are the test; nobody tests it separately.
5. **One warning** for the trap, and **one note on scope** that says where the attachment is.

Everything else (links, logs, traces, line-by-line evidence, decisions already made) goes in a companion for agents, folded in a `<details>` block at the end of the body, or in a file attached to the issue when it is long. Mark every type, method, file and command as code. Whoever takes the issue sizes it (the take-work skill); sizing never stands in the way of a claim. An issue with several separate defects gets a task list, one line per defect; each line is ticked with the pull request number that fixes it.

## Claiming and releasing work

Work moves through four states, shown on the issue and its pull request: **Ready** (open and confirmed by a maintainer, with no assignee and no `claimed` label), **Claimed**, **In review** and **Done**.

- **Claim:** comment `/claim` on a line of its own on the issue (add "branch `fix/N-short-name`" on the next line if you like). A maintainer assigns you, or adds the `claimed` label when GitHub will not let us assign you; the issue is now **Claimed**. Claim one item of a multi-item issue by naming it in the same comment.
- **Show progress:** open a draft pull request with `Closes #N` at your first commit. It appears on the issue at once, so nobody starts the same work.
- **In review:** mark the pull request ready for review; the work is now **In review**. It is **Done** when the pull request merges.
- **Release:** comment `/release` on a line of its own when you stop. A maintainer removes the assignee and the `claimed` label, and the issue is **Ready** again. Your branch stays, and the next person may build on it with credit.
- **Stale claims:** after 7 days with no commit or comment, a maintainer asks on the issue whether you are still working on it. After 7 more days with no answer, the issue goes back to **Ready** with a note. Nobody takes over a claim without that question asked in public first.

## Sizing

A size measures how much is unknown and how much can go wrong, not hours. It is the count of "yes" answers to the questions below (sizing rubric version 1). Each answer cites evidence (the issue, a file, a pull request) or says "unknown"; never guess.

| # | Question | Past amber changes it would have flagged |
|---|---|---|
| 1 | Does the change need a release of another repository first (Mica, Beryl, Crystal)? | #1538 closed unmerged waiting for mica#62; #1576 and #1578 waited on Mica and Beryl releases |
| 2 | Does the issue hold more than one separate defect? | #1571 (four items) was fixed twice, in #1591 and #1594; one item of #1564 was fixed inside #1585 unnoticed; #1565 needed #1583 and then #1589 |
| 3 | Does correctness depend on timing, fibers or concurrent connections? | the stress spec #1544 added failed on macOS until #1573; #1532 needed #1533 after review |
| 4 | Can the result differ by Crystal version or operating system? | #1434 (beta.7 did not compile on Crystal 1.20); #1592 failed on Crystal 1.20.0; #1533 reads different TCP state numbers on Linux and macOS |
| 5 | Does it change behavior that generated apps or other shards rely on (a public method, a default, amber_cli's templates)? | #1595 changed which body an action writes; #1546 depends on the pipeline amber_cli generates; #1461 (an environment setting not applied) |
| 6 | Does it touch a path listed in [SECURITY.md](../SECURITY.md) as always reviewed? | #1580 (eleven fixes across 74 files) |
| 7 | Is the smallest or largest valid value of some input undecided? | #1584 (a sixth format overflowed a `UInt16`); #1582 (`q=0` and version bounds) |
| 8 | Does it change state that outlives one request (class variables, pools, shared buffers, router scopes)? | #1552 and #1585 (shared mutable `Scope`); #1529 (request slots and cross-request safety fixes) |

Yes count to points: 0 is **1**, 1 is **2**, 2 is **3**, 3 is **5**, 4 is **8**, 5 or more is **13**. Sizing never stands in the way of a claim: whoever takes the issue sizes it, claims it, and at 8 or 13 proposes a split in the same comment.

Post the answers as one comment on the issue, ending with `Sizing rubric v1: N points`. When a change sized small turns out hard, say on the issue which question should have been a yes; that is how the questions improve. A new rubric version is replayed on past issues before it is used, and old scores keep the version they were made with.

## How review works

Every pull request is reviewed the same way, whoever wrote it.

- **CI on the pull request is the proof.** A result that ran only on the author's machine counts as unverified, and the description labels it so. If CI does not run a check the change depends on, adding that CI job is part of the change. Three contribution checks (new specs fail on the parent commit, every spec file runs in some CI job, the description's sections and file list match the diff) arrive as CI jobs in a follow-up pull request; until then, new specs failing on the parent commit is advisory: the reviewer checks it by reading, or in a sandbox without credentials, and writes "not run" otherwise. The reviewer checks the other two by reading, and a description that does not match the diff blocks a merge today. The absence of these CI jobs is not a missing CI check.
- **The rules are data.** The review applies [`docs/contributing/review_rules.yml`](../docs/contributing/review_rules.yml) and writes which `rules_version` it applied. Rules with a pattern are checked by the scan in the pre-review skill (amber-lsp will check them once it reads this file); rules with kind `builtin` use amber-lsp's own rules; rules marked `judgment` are checked by the reviewer.
- **The review states** the commit it read, a verdict (APPROVED or NEEDS CHANGES), each finding as MAJOR or MINOR, and the rules version.
- **Re-review** judges each MAJOR again against the new commits, and reviews whatever else the new commits changed.

**MAJOR** (the pull request does not merge until it is fixed):

- A rule in `review_rules.yml` with `review_severity: MAJOR` and `enforced_from: enforced`, matched on a line the change adds or modifies.
- A failing or missing CI check.
- Something listed under "What done looks like" on the issue that the change does not do.
- Work that can get stuck with no recovery: a job, fiber or connection that can stop without reaching success or a visible failure.
- A claim in the description that the diff contradicts (a file in "Files in reading order" the diff does not change, "no behavior change" with changed behavior).
- A change to a public method, setting or default with no upgrade note (a sentence stating the old behavior and the new one, in the description, the CHANGELOG, or a guide the change updates). Advisory for now: see the next section.
- A change to a path SECURITY.md lists without a maintainer's recorded approval. Such a change merges only with the recorded approval of a maintainer of the framework, as listed in [MAINTAINERS.md](../MAINTAINERS.md). The approval is an approving GitHub review of the head from a listed maintainer. When the author is a listed maintainer who wrote the change by hand, or an agent working under a maintainer's account, that maintainer records the approval as a comment on the pull request that names the reviewed head SHA, alongside an independent review of that head. A maintainer's own hand-written change is approved the same way as their agent's.

**MINOR** (fix it in this pull request or file an issue for it):

- A rule match on a line the change did not touch.
- Wording of doc comments and messages; naming that reads correctly but could read better.
- Style the formatter does not decide (a `class` that could be a `struct` or `record`, a `.try` chain that a named local would make clearer, eager string building in a log call).

**Never a MINOR**, however small or however labeled (an item that is advisory today, listed in the next section, is reported as advisory until it starts blocking):

- An unmet item of "What done looks like", even one called a follow-up. Only the issue's author or a maintainer removes an item, by editing the issue.
- A missing boundary test, or a new test that passes on the parent commit.
- A deleted, skipped or loosened spec without a reason and a same-layer replacement.
- An unpinned dependency or an action not pinned to a commit SHA.
- A finding on a line the change adds or modifies in a path SECURITY.md lists as always reviewed. (A rule match on an untouched line there stays MINOR, as everywhere.)

## What blocks a merge today, and what starts blocking later

Every review lists both groups. Only the first group can stop a merge. The second group is reported in its own "Advisory (will start blocking)" section with its own count, so you can fix those items now, before they block.

**Blocks a merge today:**

- Reading the issue and its comments, and claiming the work, before you start, when the change has an issue.
- A complete description: every section of the template filled, and the file list and Scope matching the diff.
- One concern per pull request, merging cleanly into `v2-dev`.
- Every CI job on the pull request passing, and the changed code run by CI.
- A golden test for each changed behavior, run through the real code.
- A reason and a same-layer replacement for every deleted, skipped or loosened spec.
- Every item under "What done looks like" on the issue done.
- A cap or a reachable removal for every collection that a recurring path appends to, with a drain that raises when it cannot drain.
- `shard.yml` holding package facts only; application and feature settings live in the application's configuration.
- Dependencies pinned to an exact version with a checksum, and CI actions pinned to a commit SHA.
- A maintainer's recorded approval of any change to a path SECURITY.md lists ([MAINTAINERS.md](../MAINTAINERS.md) names the maintainers).

**Starts blocking later.** Each rule says when, in its `becomes_enforced_when` field:

- New specs fail on the parent commit: once the CI job that checks it (it arrives in a follow-up pull request) runs on every pull request and is green on `v2-dev`.
- No unreachable code: once a CI job running `crystal tool unreachable` (a later pull request) runs on every pull request and is green on `v2-dev`.
- No whole-list search on a path that runs repeatedly: once amber-lsp reports it and that check is green on `v2-dev`, or the project lead switches it on. Judged only on the lines a pull request adds or changes.
- One release after the rules land, judged only on the lines a pull request adds or changes: doc comments on public API; full type signatures on public methods; upgrade notes; boundary tests at both edges and one step outside, with the specific error asserted, operation-breaking boundaries first, and one failing spec per field; no `not_nil!` to drop nil; no query per row.
- Review aids with no switch date yet: clean commits whose subjects name the issue, callers of changed code covered by specs, and a small model reading the change correctly.

## Decisions

When a change makes a choice someone could re-argue later (a limit, a default, a trade-off), record it under [`docs/decisions/`](../docs/decisions/README.md) and link it from the pull request.

## Style

- [Crystal coding style](https://crystal-lang.org/reference/latest/conventions/coding_style.html), enforced by `crystal tool format --check`.
- [Documenting code](https://crystal-lang.org/reference/latest/conventions/documenting_code.html): every public type and method.
- Specs live in `spec/`, mirroring `src/`. `describe` names a type or `"#method"`; `it` states what happens; boundary cases sit in contexts named `at the boundary: ...` and `just past the boundary: ...`.
