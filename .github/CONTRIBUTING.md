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

Work moves through four states. You read each one from the issue and its pull request: **Ready** (the issue is open, a maintainer's comment confirms it, and it has no assignee and no `claimed` label), **Claimed** (it has an assignee or the `claimed` label), **In review** (its pull request is open and no longer a draft) and **Done** (the pull request is merged).

- **Claim:** comment `/claim` on a line of its own on the issue (add "branch `fix/N-short-name`" on the next line if you like). A workflow assigns you, adds the `claimed` label and replies with what the claim means. When someone else holds the issue, it says who and changes nothing. No reply after a few minutes means GitHub dropped the run: comment again. Claim one item of a multi-item issue by naming it in the same comment.
- **Show progress:** open a draft pull request with `Closes #N` at your first commit. It appears on the issue at once, so nobody starts the same work.
- **In review:** mark the pull request ready for review; the work is now **In review**. It is **Done** when the pull request merges.
- **Release:** comment `/release` on a line of its own when you stop. The workflow removes you and the `claimed` label, and the issue is **Ready** again. A `/release` from a maintainer listed in [MAINTAINERS.md](../MAINTAINERS.md) releases any holder. Your branch stays, and the next person may build on it with credit.
- **Stale claims:** after 7 days with no comment from the holder on the issue and no update to a pull request of theirs that links it, a workflow asks on the issue whether they are still working on it. After 7 more days with no answer, it releases the claim with a note. Nobody takes over a claim without that question asked in public first. ([Decision record 0002](../docs/decisions/0002-claims-lapse-after-two-quiet-weeks.md))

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

- **CI on the pull request is the proof.** A result that ran only on the author's machine counts as unverified, and the description labels it so. If CI does not run a check the change depends on, adding that CI job is part of the change. Five `contributor-process/...` statuses also run on every pull request to `v2-dev`. They tell you what is still missing; a person decides the merge (see [How each step is checked](#how-each-step-is-checked)). Three contribution checks (new specs fail on the parent commit, every spec file runs in some CI job, the description's sections and file list match the diff) arrive as CI jobs in a follow-up pull request; until then, new specs failing on the parent commit is advisory: the reviewer checks it by reading, or in a sandbox without credentials, and writes "not run" otherwise. The reviewer checks the other two by reading, and a description that does not match the diff blocks a merge today. The absence of these CI jobs is not a missing CI check.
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
- A change to a path SECURITY.md lists without a maintainer's recorded approval. Such a change merges only with the recorded approval of a maintainer of the framework, as listed in [MAINTAINERS.md](../MAINTAINERS.md). The approval is an approving GitHub review of the head from a listed maintainer. When the author is a listed maintainer who wrote the change by hand, or an agent working under a maintainer's account, that maintainer records the approval as a comment on the pull request that names the reviewed head SHA, alongside an independent review of that head. A maintainer's own hand-written change is approved the same way as their agent's. A maintainer may have their own agent, working under the maintainer's account, post the `Approved: <full head SHA>` comment after a fresh independent review of that head finds no MAJOR; the comment says an agent posted it on the maintainer's instruction. The `contributor-process/maintainer-review` status looks for both forms of approval and shows what it found; for the comment use a plain standalone line `Approved: <full 40-character head SHA>`. Older approval lines containing extra punctuation or explanation should be reposted in this format. The reviewer and the maintainer check the approval themselves, and whether the review beside the comment is independent.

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
- Boundary tests for each new or changed behavior, judged on the lines a pull request adds or changes: a boundary table in the description, and specs for the smallest valid value, the largest valid value and one step outside each, with the specific error class and message asserted, and the inputs that break the operation (overflow, empty, nil, too large to read, bad encoding) tested before business limits. Where a published standard governs the input (an RFC for HTTP, cookies, headers, URIs, mail or WebSocket frames), the limits come from it and the table names the RFC and section. The project lead ruled on 2026-12-09 that boundary testing is the standard for AI-written code, so these block today.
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
- One release after the rules land, judged only on the lines a pull request adds or changes: doc comments on public API; full type signatures on public methods; upgrade notes; one failing spec per field; no `not_nil!` to drop nil; no query per row.
- Review aids with no switch date yet: clean commits whose subjects name the issue, callers of changed code covered by specs, and a small model reading the change correctly.

## How each step is checked

Reviews and a maintainer's approval decide a merge, and a person makes that decision. The workflows help you get there. Each step below is one or more of these kinds:

- **Form:** a field GitHub makes you fill in before an issue opens.
- **Status:** one of the five `contributor-process/...` statuses. It tells you what is still missing. It is information.
- **Prompt:** a comment or a skill that puts the next step in front of you and your agent at the moment it applies.
- **CI:** the jobs that build the change and run its specs.
- **Judgment:** a person decides, and the table says why.

| Step | How it is checked | Where you see it |
|---|---|---|
| Open an issue in the takeable shape | **Prompt:** the file-issue skill (search first, one problem per issue, pick the form, a short body in a fixed order, the depth folded into a companion for agents). **Form:** the issue forms require what is wrong and what done looks like, and for a bug the steps, the expected result, the actual result and the versions; blank issues are off | the form at **New issue**; `.claude/skills/file-issue/SKILL.md` |
| Security problems stay private | **Form:** the issue chooser links private vulnerability reporting, and the bug form requires a box saying the report is not a security problem | **New issue**; [SECURITY.md](../SECURITY.md) |
| Read AGENTS.md and run take-work before any code | **Prompt:** the first lines of every issue form, and the comment a workflow posts on every new issue | the form; the issue's first comment |
| A maintainer confirms the issue | **Judgment:** whether a change is wanted is a product call | a maintainer's comment on the issue |
| Read the thread before starting | **Prompt:** the new-issue comment and the take-work skill; **judgment** of whether it was read, because no workflow can see what someone read | the issue's first comment |
| Claim the issue | **Prompt:** `/claim` assigns you. **Status:** `contributor-process/issue-claimed` shows red until every issue the pull request closes is assigned to its author | the workflow's reply on the issue; the pull request's checks |
| A claim someone else holds | **Prompt:** `/claim` on a held issue is refused with the holder's name | the workflow's reply on the issue |
| Stale claims | **Prompt:** the daily workflow asks the holder after 7 quiet days and releases the claim 7 days after an unanswered question | comments on the issue |
| Size the work | **Judgment:** the answers need evidence a person weighs; the take-work skill writes the table | the sizing comment on the issue |
| Link the issue | **Status:** `contributor-process/issue-linked` shows red until the description says `Closes #N` for an open issue (at most 10), or `No issue: <why>`; whether that reason holds is a maintainer's **judgment** | the pull request's checks |
| Fill in the template | **Status:** `contributor-process/description` shows red until every section is filled in and the rules version is current | the pull request's checks |
| The author's gate (pre-review) | **Status:** `contributor-process/author-gate` shows red until the newest pre-review result from the author, or from a maintainer listed in MAINTAINERS.md, names the current head, the current rules version and `Verdict: READY`. It passes with "docs only" when every changed file is Markdown outside SECURITY.md's list. The result is a person's own report: the status shows it was given for this commit, CI and review show whether it is true | the pull request's checks; the pre-review comment |
| CI passes | **CI:** every job of the CI workflow passes; the reviewer reads the results | the pull request's checks |
| An always-reviewed path changed | **Status:** `contributor-process/maintainer-review` shows red until a maintainer listed in [MAINTAINERS.md](../MAINTAINERS.md), other than the author, approves the current head with a GitHub review; or, when the author is a listed maintainer (by hand, or through an agent under that account), until that maintainer comments `Approved: <full head SHA>`. A change of 300 files or more shows red until the same approval, because GitHub does not list them all. Whether the review beside such a comment is independent is a **judgment**, because the account is the same. The merge needs the approval itself, and a person checks it | the pull request's checks |
| First pull request | **Prompt:** a comment naming the five checks, `/recheck` and the skills | the pull request's first comment |
| Review verdict, MAJOR and MINOR | **Judgment:** a reviewer applies [`review_rules.yml`](../docs/contributing/review_rules.yml); the rules with a pattern also run in the pre-review scan | the review |
| One concern per pull request | **Judgment:** what counts as one concern depends on the change | the review |

The statuses run again on every push and every edit of the description; an edit of the title alone starts no run. Each push runs in two steps: the **Contributor process (pull request)** check judges the pull request with a read-only token, then a run from `v2-dev` checks its record and sets the statuses, usually a few minutes later. For your first pull request from a fork, GitHub waits for a maintainer to approve that check before it runs, so the statuses appear after the approval. GitHub runs no pull request check while the pull request has a merge conflict: resolve it, or comment `/recheck` ([decision record 0005](../docs/decisions/0005-contributor-process-runs-in-two-steps.md)). A pre-review result posted by the author or a maintainer reruns them too. Use a plain report or wrap the entire report in one matching backtick or tilde fence with an optional `text` tag. Quoted examples do not count. Editing or deleting a report or approval refreshes the current evidence. Repost an older embedded report as a standalone report, then use `/recheck` if needed. After anything else (a claim, an approving review, a later request for changes), comment `/recheck` on the pull request; it works for the author, members and collaborators. How the statuses are set, and what must be true before they could become required: [decision record 0001](../docs/decisions/0001-contributor-process-statuses-are-set-from-v2-dev.md).

Cases with their own rule:

- **Opened before the process:** pull requests numbered up to 1630 pass `description` and `author-gate`. The other three statuses judge them like any other.
- **A bot's pull request, or an author who stopped answering:** a maintainer listed in MAINTAINERS.md edits the description (a bot's gets `No issue: <why>`), runs pre-review on the head and posts the result.
- **Two open pull requests on one commit:** a status belongs to the commit, so each status passes only when it passes for both. Close one or push a new commit, then comment `/recheck`. Past three on one commit, every status shows red.

## Using this process in another repository

Create both files below. Keep their filenames, workflow names, and matching 40-character Amber commit IDs. The example targets `main`. For another default branch, change `branches` and both `default_branch` values together.

### `.github/workflows/contributor-process-pull-request.yml`

```yaml
name: Contributor process (pull request)
on:
  pull_request:
    branches: [main]
    types: [opened, edited, synchronize, reopened, ready_for_review, converted_to_draft, closed]
cache-mode: none
permissions: {contents: read, issues: read, pull-requests: read}
jobs:
  record:
    uses: amberframework/amber/.github/workflows/contributor-process-pull-request.yml@6e1b9c9bd677713e011f81f73b1935d635339499
    with: {default_branch: main}
```

### `.github/workflows/contributor-process.yml`

```yaml
name: Contributor process
on:
  issues: {types: [opened, reopened, closed, assigned, unassigned, labeled, unlabeled]}
  issue_comment: {types: [created, edited, deleted]}
  workflow_run: {workflows: ["Contributor process (pull request)"], types: [completed]}
  schedule: [{cron: "17 9 * * *"}]
  workflow_dispatch:
cache-mode: none
permissions: {actions: read, contents: read, issues: write, pull-requests: read, statuses: write}
jobs:
  apply:
    uses: amberframework/amber/.github/workflows/contributor-process.yml@6e1b9c9bd677713e011f81f73b1935d635339499
    with: {default_branch: main}
```

Create the `claimed` label and enable issues and Actions. Comment `/claim` on an open issue. Put `Closes #N` under `## Issue` in your draft PR. Use `/release` on the issue to give it back. After changing a claim, comment `/recheck` on the PR. For a change that needs no issue, give a reason of at least three words on a `No issue:` line. Each closing reference must use a number from 1 through 4294967295. Zero or overflow fails both issue checks even alongside a valid link or exemption. Write commands as the first word of a plain line. Leave a blank line after a quoted paragraph before giving a command. Keep a closing keyword and issue number together in ordinary prose. Plain mentions, quotes, fenced examples, duplicate claims and rejected releases leave PR statuses and the board alone. A complete pre-review report can be posted as prose or wrapped in a single text fence. Editing or deleting a review marker rechecks the remaining evidence. Use a separate plain line with `Approved: <full head SHA>` for maintainer approval.

The reader uploads a record with a read-only token. The writer runs from the caller's default branch and checks the current PR again. Both build the Amber revision named by the caller using [GitHub.com's workflow identity](https://docs.github.com/en/actions/reference/workflows-and-actions/contexts#example-usage-of-job-context-workflow-identity). Update both pins in one reviewed change.

Set these inputs identically on both jobs.

| Input | Meaning |
|---|---|
| `default_branch` | Required target and policy branch. Use 1–255 ASCII letters, digits, underscores, dots, slashes or hyphens. Start with a letter, digit or underscore. Use valid Git branch components. |
| `claim_label` | Defaults to `claimed`. Use 1–50 ASCII letters, digits, spaces or `._:-`, starting with a letter or digit and ending with a nonspace. |
| `review_gates` | Defaults to `none`. Use `all` or a comma-separated subset of `description,author-gate,approval` with each name once. Link and ownership always apply. |

### Changing the claim label

The writer and project compare ASCII label names case-insensitively. For a capitalization-only change, rename the existing label in place and align both caller inputs. Keep that label on every reserved issue. The migration below applies when the names differ after case folding.

Keep `claimed` on an existing installation unless you need a new label. If you change it, use a short maintenance window.

1. Record the current holders and the issues intentionally reserved by label alone. Announce the pause, disable the writer workflow, and let all running or queued claim, release, sweep and project jobs finish. Record comments that arrive during the pause.
2. Read the assignments and labels again. Compare the issue history with the inventory for new claims, manual changes, releases and expirations. If you already applied both labels, remove the replacement from issues released or expired since backfill. Have a maintainer confirm any uncertain reservation before proceeding.
3. Apply the replacement to every current claim and confirmed label-only reservation. Verify the complete set against the refreshed inventory, then switch both caller inputs in one reviewed change. Keep the old label until the new setup is verified.
4. Re-enable the writer and process commands received during the pause in order. Verify assignment, release, the daily sweep, reserved issues and status refreshes. Recheck affected PRs with `/recheck`. Reconcile the inventory once more, including releases and expirations, before removing the old label.

### Review and project settings

The description check uses `.github/pull_request_template.md` and `docs/contributing/review_rules.yml`. The author check uses the rules, `SECURITY.md`, and `MAINTAINERS.md`. Approval uses the latter two files. Supply the same sections and tables as Amber for each enabled check. Missing required files stop the run. Without a maintainer list only holders can release their claims.

For existing CLI users, omit `--pull-request` to select the PR in the event. An explicit number must be between 1 and 4294967295. For a top-level `pull_request` event it must match the event’s PR number. An explicit number overrides the ambient issue number and command filter on an `issue_comment` event. Only a top-level `pull_request` event can produce a `--record-to` file. Zero and negative values are rejected. The contributor scripts now use `UInt32` for issue numbers, PR numbers and rule versions. Custom `GithubConnection` implementations must supply `remaining_requests : UInt32` from the most recent response (zero if unavailable) and return the confirmed remaining logins as `Array(String)` from `remove_assignee`. Use an explicit empty array to confirm that nobody remains. If the assignee list is missing or null, the writer requires a readback and preserves the reservation when confirmation is unavailable. The writer reports every PR that shares a failed head so each can be rechecked.

For project updates, set `project_number` on **apply** to a quoted integer from `1` through `2147483647` and add `secrets: {project_token: "${{ secrets.CONTRIBUTOR_PROJECT_TOKEN }}"}` to that job. The token needs read access to issues and pull requests and write access to the owner's project. With the default `none`, the job makes zero project requests. Configure project membership with the project's auto-add rules.

Create a single-select field called `Status` with the exact options `Ready`, `Claimed`, `In review`, and `Done`. An optional `Blocked` status preserves manual holds. The workflow replaces other custom statuses on active issue cards with the calculated status. It preserves archived cards. It reads 50 cards per page and checks each required nested list for completeness before writing. More than 100 assignees or linked PRs on an assigned open issue, or more than 100 labels on an unassigned open issue, stops reconciliation with an error.

An open issue becomes Claimed when assigned or marked with the configured claim label. A label without an assignee reserves the issue until a maintainer resolves it. A matching ready PR by a holder moves the card to In review. Closing the issue moves it to Done. A draft or unmerged close returns the card to Claimed while assigned. Reopening an issue recalculates its status. The writer rereads each proposed card immediately before updating it. It defers cards whose status changed or which were archived since the first read. A concurrent edit after the last read can still race the write. The daily run repairs missed updates.

Once the writer is on the default branch, verify both `contributor-process/issue-linked` and `contributor-process/issue-claimed` on a fresh PR. Link an unassigned issue, claim it, release it, and reassign it. Confirm ownership fails, passes, fails and then reflects the new holder without a new push. The writer refreshes affected PRs after claim commands, manual assignments, closure and reopening. The daily sweep passes confirmed releases and uncertain assignments to the writer. If GitHub loses a removal response and the confirmation read also fails, the sweep reports the failure and requests a fresh ownership check. An issue with the claim label alone stays reserved and is rechecked until a maintainer resolves it. The writer groups one listing of open PRs by head and refreshes the affected heads. Before publishing, the writer confirms affected groups against a fresh branch listing, including PRs that recently joined from unrelated commits. Each verification batch shares one confirmation listing across its groups. If a PR moves, closes, or changes target, the writer defers both the original and destination groups for one retry with its own membership confirmation. If the writer cannot verify every membership, it defers the batch and lists the PRs to recheck. Before writing, it rereads each PR whose result counts. It checks for 35 remaining API requests for a single PR, 36 for two and 38 for three, including the first confirmation page. It checks the actual remaining allowance again after pagination. It checks again before publishing for up to ten issue reads per PR plus four status writes. Four live PRs on one head trigger the existing refusal with only four writes. The writer reports skipped or failed PR numbers. Use `/recheck` on those PRs once API access returns.

Claim and release commands share a repository queue with the daily sweep. Before expiring a claim, the sweep rereads the issue and timeline. A fresh assignment or recent holder activity preserves the claim. The three status writers share a repository queue so each reads live ownership after the previous writer finishes. GitHub accepts up to 100 pending jobs per queue. If GitHub cancels a command, post it again after the queue drains. To lint these examples and the provider, use the [actionlint 1.17.1 release](https://github.com/kjanat/actionlint/releases/tag/v1.17.1) pinned by checksum in the self-test. It validates the queue and cache settings.

The recorder reports upload success. The writer publishes the issue checks separately. Review both on every PR. The two files leave branch rules unchanged. Before making statuses mandatory, meet [decision 0001's requirements](../docs/decisions/0001-contributor-process-statuses-are-set-from-v2-dev.md) for the expected source, comparison and API budget. Keep existing branch checks in place.

## Decisions

When a change makes a choice someone could re-argue later (a limit, a default, a trade-off), record it under [`docs/decisions/`](../docs/decisions/README.md) and link it from the pull request.

## Style

- [Crystal coding style](https://crystal-lang.org/reference/latest/conventions/coding_style.html), enforced by `crystal tool format --check`.
- [Documenting code](https://crystal-lang.org/reference/latest/conventions/documenting_code.html): every public type and method.
- Specs live in `spec/`, mirroring `src/`. `describe` names a type or `"#method"`; `it` states what happens; boundary cases sit in contexts named `at the boundary: ...` and `just past the boundary: ...`.
