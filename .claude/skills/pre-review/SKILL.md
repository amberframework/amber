---
name: pre-review
description: Load after prepare-pull-request and before you mark a pull request to amberframework/amber ready or ask anyone to review it. The author's gate - twelve named checks, each PASS, FAIL or N/A with one line of evidence, ending READY or NOT READY. Not for reviewing someone else's pull request (use code-review).
---

# pre-review

Skill version: 7
Stage 3 of 5: take-work, prepare-pull-request, pre-review, code-review, re-review.
The author runs it on their own pull request. The checks are the ones the reviewer applies, run earlier, so the reviewer finds nothing you could have found alone. Its step 3 (the rule scan) is the one code-review points to.

## Reads

- The pull request: `gh pr view $PR -R $REPO --json number,title,body,headRefOid,baseRefName,files,commits`, and `gh pr checks $PR -R $REPO`.
- The diff from prepare-pull-request step 2 (`BASE` and the head), and the full text of every changed file.
- `.github/pull_request_template.md` as it stands at `BASE` (`git show "$BASE":.github/pull_request_template.md`): the `## ` headings, to check the description has each. When the base has no file by that name, the checks that read the template (check 11, and the boundary table in check 5) are N/A for this pull request; an older template under another name, such as `.github/PULL_REQUEST_TEMPLATE`, does not stand in for it.
- `docs/contributing/review_rules.yml`: top-level `rules_version` (`grep -m1 '^rules_version:'`); for each rule `id`, `title`, `enforced_from`, `becomes_enforced_when`, `lines_judged`, `applies_to`, `exclude_from`, `check.kind`, `check.pattern` (kind `line_regex`), `check.rule` and `check.also` (kind `builtin`), `check.program` and `check.command` (kind `ci`), `exceptions`, and `examples.good` and `examples.bad` (kind `judgment`).
- `.github/CONTRIBUTING.md`, "What blocks a merge today, and what starts blocking later": which checks that are not rules block today.

## Steps

```sh
REPO=amberframework/amber; PR=5678
UPSTREAM=$(git remote -v | awk '/amberframework\/amber(\.git)? \(fetch\)/{print $1; exit}')   # the remote that is amberframework/amber
git fetch $UPSTREAM; BASE=$(git merge-base $UPSTREAM/v2-dev HEAD); HEAD_SHA=$(git rev-parse HEAD)
```

You run this on your own pull request, so building and running its code here is your own code on your own machine.

1. Confirm the pushed head is the one you test: `gh pr view $PR -R $REPO --json headRefOid --jq .headRefOid` equals `$HEAD_SHA`. When it does not, push your branch first (prepare-pull-request step 3, which asks the person you work for before it pushes).
2. Pick the rules that apply: each rule whose `applies_to` glob matches a file in `git diff --name-only "$BASE" HEAD` and whose `exclude_from` does not.
3. Scan the added lines. This is the rule scan code-review step 5 also uses.
   - For each `line_regex` rule, print every added line that matches `check.pattern`, as `path:line: text`. The pattern is PCRE; pass it through the environment so its quotes survive the shell:
     ```sh
     git diff -U0 "$BASE" HEAD -- <applies_to globs> | PAT='<check.pattern>' perl -ne '
       if (/^\+\+\+ b\/(.*)/) { $f = $1; next } if (/^@@ -\S+ \+(\d+)/) { $n = $1; next }
       next if /^-/; if (s/^\+//) { print "$f:$n: $_" if /$ENV{PAT}/; $n++ }'
     ```
   - For each `builtin` rule, run amber-lsp and keep diagnostics named `check.rule` or `check.also` on added lines:
     `amber-lsp check --since "$BASE" --format text` (library rules, changed lines only), and `amber-lsp --check <file>` for each changed `src/` file (the `fsdd/` rules; keep only lines the diff adds).
   - For each `ci` rule, find its job in `gh pr checks`; with no job, run `check.command` (or, for `fail_on_parent`, prepare-pull-request step 6) and label the result "ran locally".
   - For each `judgment` rule, read the changed code against its `title`, its `examples.good` and `examples.bad`.
   - A match covered by one of the rule's `exceptions` is N/A for that rule; quote the exception.
   - A rule with a `lines_judged` field is judged only on lines the diff adds or changes; skip matches on lines it did not touch.
   - A `ci` rule with `enforced_from: advisory` whose job does not exist yet, and that you could not run, is N/A with "not run: " and its `becomes_enforced_when`; list it under Unverified in the Output and do not count it.
4. Run the plain reader. Start a fresh session on the cheapest model you have, with no tools and no project files (Claude Code: `claude -p --model haiku`), and give it only the diff and the full changed source files:
   ```sh
   { cat plain_reader_prompt.txt; git diff "$BASE" HEAD
     for f in $(git diff --name-only "$BASE" HEAD -- 'src/**'); do echo "=== $f"; cat "$f"; done; } | claude -p --model haiku
   ```
   `plain_reader_prompt.txt`: "You see a code change and the files it touches, nothing else. For each new or renamed type, method, constant, parameter and setting, say in one sentence what it means and does. For each changed method, say what happens when its input is empty (empty string, empty collection, nil, zero) and when it fails (invalid input, an I/O error). Answer only from the code."
   Compare each answer with the code. A misreading the name or code supports is a finding in four parts: the identifier, what the model took it to mean, what it does, and a proposed name or one-line comment. When the code plainly says otherwise, the model misread and there is no finding.
5. Fill the table. Each check is PASS, FAIL, ADVISORY or N/A with one line of evidence (a command and its result, a `path:line`, or a quote). A CI job on the head that ran the step counts as running it: quote the job and its last line. A check that neither you nor CI ran is FAIL with "not run: <reason>" (ADVISORY when the check is advisory; N/A, as step 3 says, for an advisory `ci` rule whose job does not exist yet).
   - The Blocks column says what decides a check. `enforced`: a failure is FAIL. `advisory`: a failure is ADVISORY. `per rule`: a failure of a rule with `enforced_from: enforced` is FAIL; a failure of a rule with `enforced_from: advisory` is ADVISORY. A check with both kinds of failure is FAIL.
   - Every ADVISORY failure also goes in the Output's "Advisory (will start blocking)" section: one entry per failure, with the rule id (or the check), `path:line`, and the rule's `becomes_enforced_when` (for a check that is not a rule: what CONTRIBUTING's "Starts blocking later" list says for it).
   - Every `path:line` is the line number in the file at the head commit (`git show HEAD:<path>`, or `gh api "repos/$REPO/contents/<path>?ref=$HEAD_SHA"`), never a position in the diff or a hunk.
   - A failure that repeats another one in this run (the same defect at the same `path:line`, found by two checks or two rules) is written once, in the first check that found it, naming every rule id it breaks, and counted once.

| # | Check | Blocks | PASS when |
|---|---|---|---|
| 1 | Own work cleaned | advisory | `git status --short` is clean (in your checkout; without one, judge the diff alone); no debug output (`puts`, `p`, `pp`), scratch or evidence files in the diff; every commit subject names the issue; no "wip" subject |
| 2 | The code was run | enforced | you or a CI job on the head exercised the changed path (a spec run or a program); quote its last line; formatter clean (`crystal tool format --check`, locally or in that job) |
| 3 | Specs exercise the changed code | enforced | each changed method in `src/` is called by a spec through the real method, not a copy or a double (by a changed spec when its behavior changed); rule `amber-review/spec-loosened-needs-reason` holds |
| 4 | A golden test exists | enforced | rule `amber-review/golden-test` holds for each changed behavior |
| 5 | Boundaries at both edges and one step outside | per rule | the four `amber-review/boundary-*` rules, `amber-review/specific-error-asserted`, `amber-review/operation-breaking-boundaries-first` and `amber-review/each-field-fails-alone` hold; the description's boundary table (when the template at `BASE` has one) has a row for every input the change accepts, names each spec, and names the RFC section for a limit a published standard sets; a missing table or row is FAIL |
| 6 | New specs fail on the parent | per rule | prepare-pull-request step 6 gives no NO EVIDENCE and no BROKEN example; quote its command and the parent's failing assertion |
| 7 | Neighbors and callers covered | advisory | for each changed public name, `git grep -n '<name>' HEAD -- src spec` lists its callers outside the diff, and each has a spec that still passes (a passing CI spec job on the head shows this) |
| 8 | Public API documented and fully typed | per rule | `amber-review/public-api-doc-comment` and `amber-review/public-method-full-signature` give no match on added lines (step 3) |
| 9 | No listed anti-pattern on added lines | per rule | every other applicable rule from step 2 (for example `amber-review/not-nil-to-drop-nil`, `amber-review/one-query-per-row`, `amber-review/unreachable-code`, `amber-review/pinned-shard-dependencies`, `amber-review/pinned-ci-actions`) gives no match on added lines |
| 10 | A small model reads the change correctly | advisory | step 4 gives no finding |
| 11 | Description complete, file list matches the diff | enforced | every `## ` heading of the template is present and filled or `None`; Files in reading order equals `git diff --name-only "$BASE" HEAD`; Scope agrees with the diff |
| 12 | One concern, merges cleanly | enforced | the change serves the one issue item, or the items the description's Issue section names; `gh pr view $PR -R $REPO --json mergeable --jq .mergeable` is `MERGEABLE`, or the pull request is already merged |

N/A is allowed only where the check cannot apply (for example check 5 for a change with no input, stated under Scope), with the reason as evidence.

6. The verdict is READY when no check is FAIL, otherwise NOT READY. ADVISORY checks never change the verdict; they show what will start blocking. Fix each FAIL and run this skill again on the new head. Mark the pull request ready (`gh pr ready $PR -R $REPO`) only on READY, and paste the Output as a comment so the reviewer can read it: `gh pr comment $PR -R $REPO --body-file pre_review.md`. Post the Output unchanged, from the pull request author's account (a maintainer listed in `MAINTAINERS.md` may post it for a bot, or for an author who stopped answering): the `contributor-process/author-gate` status reads the newest such comment that has the line `pre-review result`, and passes only when its `Head:` is the pull request's current head, its `Rules version:` is current and its last `Verdict:` is `READY`. After every push, run this skill again and post the new Output. When every changed file is Markdown outside SECURITY.md's list, the status passes with "docs only" and needs no comment. The status is information for you and the reviewer; a person decides the merge. Both commands change the pull request in public: print `pre_review.md` and both commands, then ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing.

## Output

```text
pre-review result
Skill version: 7
Rules version: <rules_version>
Pull request: <REPO>#<PR> "<title>"
Head: <full SHA>; base v2-dev at <full SHA>

| # | Check | Result | Evidence |
|---|---|---|---|
| 1 | Own work cleaned | PASS / FAIL / ADVISORY / N/A | <one line> |
| 2 | The code was run | PASS / FAIL / ADVISORY / N/A | <one line> |
| 3 | Specs exercise the changed code | PASS / FAIL / ADVISORY / N/A | <one line> |
| 4 | A golden test exists | PASS / FAIL / ADVISORY / N/A | <one line> |
| 5 | Boundaries at both edges and one step outside | PASS / FAIL / ADVISORY / N/A | <one line> |
| 6 | New specs fail on the parent | PASS / FAIL / ADVISORY / N/A | <one line> |
| 7 | Neighbors and callers covered | PASS / FAIL / ADVISORY / N/A | <one line> |
| 8 | Public API documented and fully typed | PASS / FAIL / ADVISORY / N/A | <one line> |
| 9 | No listed anti-pattern on added lines | PASS / FAIL / ADVISORY / N/A | <one line> |
| 10 | A small model reads the change correctly | PASS / FAIL / ADVISORY / N/A | <one line> |
| 11 | Description complete, file list matches the diff | PASS / FAIL / ADVISORY / N/A | <one line> |
| 12 | One concern, merges cleanly | PASS / FAIL / ADVISORY / N/A | <one line> |

Plain reader (<model>): <identifier: took it as ...; it does ...; propose ...> | no finding
Unverified: <check or rule: not run, and why> | none

## Advisory (will start blocking)
- ADVISORY 1: <rule id or check> at `<path:line>`: <what>. Becomes enforced when: <becomes_enforced_when>.
(Write "None" when there are none.)

This gate judges the change, not its author.
Advisory: <n>
Verdict: READY | NOT READY (FAIL: <check numbers>)
```

The Verdict line is always the last line. `Advisory: <n>` is the number of entries under "Advisory (will start blocking)".
