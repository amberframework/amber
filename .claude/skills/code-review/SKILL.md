---
name: code-review
description: Load when you are asked to review someone's pull request to amberframework/amber and give a verdict. It reads the pull request, its issue, the review rule data and CI, and produces a criteria table, MAJOR and MINOR findings with file and line, what was verified, and a last line "Verdict - MAJOR, MINOR, head SHA". For a pull request you reviewed before and the author has since pushed, use re-review.
---

# code-review

Skill version: 10
Stage 4 of 5: take-work, prepare-pull-request, pre-review, code-review, re-review.
The reviewer runs it. It reuses pre-review step 3 (the rule scan). Rely on the project's CI for build and spec results: read the code, the diff and the CI logs, and do not build or run the pull request on your own machine. When you want to build or run someone else's pull request (a spec you write, the fail-on-parent run, a failing input), do it only inside a disposable container or VM that holds no GitHub token, SSH key or other credential, because compiling Crystal runs the code's macros, so building a pull request runs its author's programs as you.

## Reads

- The pull request: `gh pr view $PR -R $REPO --json number,title,author,body,state,isDraft,baseRefName,headRefOid,mergeCommit,files,commits,comments`, its diff, and the full text of every changed file at the head.
- CI on the head: `gh pr checks $PR -R $REPO`.
- The issue it closes (the number after `Closes #` in the body): take-work step 1's command, for "What done looks like".
- `docs/contributing/review_rules.yml`: top-level `rules_version` (`grep -m1 '^rules_version:'`) and `untouched_code_severity`; for each rule `id`, `title`, `enforced_from`, `becomes_enforced_when`, `lines_judged`, `applies_to`, `exclude_from`, `check` (all keys), `review_severity`, `why`, `source`, `exceptions`, `examples.good`, `examples.bad`.
- `.github/CONTRIBUTING.md`, "How review works": the MAJOR list, the MINOR list and the "Never a MINOR" list; and "What blocks a merge today, and what starts blocking later": which review items that are not rules are advisory today.
- `SECURITY.md`, "Paths that always get a maintainer's review"; `MAINTAINERS.md`, the list of maintainers.

## Steps

```sh
REPO=amberframework/amber; PR=5678
UPSTREAM=$(git remote -v | awk '/amberframework\/amber(\.git)? \(fetch\)/{print $1; exit}')   # the remote that is amberframework/amber
```

1. Record the head you review and fetch it:
   ```sh
   HEAD_SHA=$(gh pr view $PR -R $REPO --json headRefOid --jq .headRefOid)
   git fetch $UPSTREAM v2-dev "pull/$PR/head:pr-$PR"
   ```
2. Find the base. Open pull request: `BASE=$(git merge-base $UPSTREAM/v2-dev $HEAD_SHA)`. Merged pull request: `BASE=$(git merge-base $HEAD_SHA <mergeCommit>^1)`, the target as it stood before the merge. Then `git diff --stat $BASE $HEAD_SHA` and `git log --oneline $BASE..$HEAD_SHA`. Read from a scratch checkout of the head (`git worktree add ${TMPDIR:-/tmp}/review-$PR $HEAD_SHA`) so your own branch stays untouched; reading files does not run them, so build nothing there.
3. Read the issue. Each item under "What done looks like" (an older issue without that heading: each item of its expected-result list, saying so in the row) (or each task-list item this pull request names) becomes one criteria row: done (PASS, with the spec that shows it) or not done (MAJOR).
4. When any changed file is on a path SECURITY.md lists, write the threat model before any finding: who the attacker is (for Amber, usually a remote client who controls request headers, cookies, bodies, uploads and WebSocket frames), what they control, and what they must not gain. Judge security findings only inside that model. Add the row "Maintainer approval (SECURITY.md path)": PASS when a maintainer named in `MAINTAINERS.md` left an approving GitHub review of the head, or, when the author is a listed maintainer who wrote the change by hand, or an agent working under a maintainer's account, that maintainer left a comment on the pull request approving it that names the reviewed head SHA, alongside an independent review of that head (`gh pr view $PR -R $REPO --json reviews,comments`); MAJOR when neither exists. Your own review is the independent review, never the approval. A maintainer may have their own agent, working under the maintainer's account, post the `Approved: <full head SHA>` comment after a fresh independent review of that head finds no MAJOR; the comment says an agent posted it on the maintainer's instruction. The `contributor-process/maintainer-review` status on the head (`gh pr checks $PR -R $REPO`) is information: it can point you to the approval, and you check the changed paths, the approval and the independence of the review yourself.
5. Apply the rules. Pick them by pre-review step 2 and scan by pre-review step 3, using `$BASE` and `$HEAD_SHA` in place of `HEAD`. One criteria row per rule that applies:
   - a rule with `enforced_from: enforced`: a match on a line the pull request adds or modifies takes the rule's `review_severity`; a match on a line it did not touch takes `untouched_code_severity`;
   - a rule with `enforced_from: advisory`: a match on a line the pull request adds or modifies is ADVISORY (never MAJOR or MINOR), listed under "Advisory (will start blocking)" with the rule's `becomes_enforced_when`; a rule with a `lines_judged` field is not judged on lines the pull request did not touch;
   - a rule whose `exceptions` cover the match is N/A, with the exception quoted;
   - a rule with no match is PASS, with the `path:line` you checked.
   - a `ci` rule with no CI job that you could not run yourself: with `enforced_from: enforced` it is MAJOR (a missing CI check), with "not run" in Where; with `enforced_from: advisory` it is N/A with "not run: " and its `becomes_enforced_when`, listed under Unverified and not counted;
   - an amber-lsp diagnostic that no rule names is a MINOR finding citing the amber-lsp rule, unless a CONTRIBUTING MAJOR item covers it.
   Quote the rule's `why` in each finding it produces.
6. Check the pull request as a whole, one row each: every CI job on the head passed (a failed or missing job is MAJOR; the five `contributor-process/...` statuses are information and are not CI jobs); every `## ` heading of the pull request template as it stands at the base (`git show $BASE:.github/pull_request_template.md`) is present; Files in reading order equals `git diff --name-only $BASE $HEAD_SHA`; Scope agrees with the diff; each changed public method, setting or default has an upgrade note; the Boundaries table under Testing has a row for every input the changed behavior accepts, each edge naming its spec and the exact error asserted one step outside, and a limit that an RFC or other published standard sets names that document and section (a table or row that is missing, or a limit that contradicts the standard it names, is MAJOR: CONTRIBUTING lists a missing boundary test under "Never a MINOR"). The Boundaries row is N/A, with the reason, for a change with no input (docs only, no behavior change) whose table reads "None" and whose Scope says so, when the diff agrees that no behavior changed. When the base has no `.github/pull_request_template.md`, the heading, Files in reading order, Scope and Boundaries rows are N/A (an older template under another name, such as `.github/PULL_REQUEST_TEMPLATE`, does not stand in for it), and a claim the description does make is still checked against the diff. An upgrade note is a sentence that states the old behavior and the new one, in the description, the CHANGELOG, or a guide this pull request changes. Each of these rows that fails is MAJOR (CONTRIBUTING: a missing CI check, a contradicted claim), except an item CONTRIBUTING lists under "Starts blocking later" (today the upgrade note), which is ADVISORY.
7. Check neighbors. For each public name the diff changes, `git grep -n '<name>' $HEAD_SHA -- src spec` and read each caller outside the diff. A caller whose behavior changed with no spec covering it is an ADVISORY finding (CONTRIBUTING lists neighbors under "Starts blocking later").
8. Cite source lines. Every `path:line` in the Output is the line number in the file at `$HEAD_SHA` (`git show $HEAD_SHA:<path>`, or `gh api "repos/$REPO/contents/<path>?ref=$HEAD_SHA"`), never a position in the diff or a hunk. Then separate what you verified from what you read. Verified: confirmed by a command you ran or a CI job, named with its result or link. Unverified: everything else, including the author's own reports in the description ("passes locally", counts, timings) until CI shows them.
9. Cap adversarial verification at the two or three findings that decide the verdict (each MAJOR, and the closest call between MAJOR and MINOR). Try to refute each one first from CI: the spec jobs' logs on the head, and the fail-on-parent job once it exists. To run something CI did not (the fail-on-parent run of prepare-pull-request step 6, a spec you write, or the failing input), do it only in the disposable sandbox described at the top of this skill: a container or VM with no credentials, because compiling Crystal runs the pull request's macros. Judge the rest by reading the code. A finding you could not refute by CI or a sandboxed run says "unverified" after its evidence.
10. Set severities with CONTRIBUTING's lists. A finding that matches any "Never a MINOR" item is MAJOR whatever else applies, unless it comes from an advisory rule or item: then it stays ADVISORY until that rule is enforced. Merge duplicates: a finding that repeats another in this run (the same defect at the same `path:line`, raised by two rules or two steps) becomes one finding at the higher of their severities, naming every rule id it breaks, and is counted once. The SECURITY.md item covers findings on lines the change adds or modifies in a listed path; a rule match on an untouched line there keeps `untouched_code_severity`. Write one line per "Never a MINOR" item: whether it applies here and which finding (or which ADVISORY entry).
11. A diff over about 300 added lines in `src/`, or over 10 changed `src/` files, may be split into file groups, each reviewed with steps 5 to 7 by a helper given only its files, the rows that apply and the issue. Merge their rows into one table.
12. Before writing, check the head again: `gh pr view $PR -R $REPO --json headRefOid --jq .headRefOid`. When it changed, review the new head from step 1.
13. Write the Output to `review.md`. Posting it is public: print `review.md` and the command (`gh pr review $PR -R $REPO --request-changes --body-file review.md` with any MAJOR, otherwise `--comment` or `--approve`), then ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing. For a merged or closed pull request, keep the Output as a file and post nothing.

## Output

The Category column names the kind of each row (`test`, `api`, `anti-pattern`, `dependency`, `issue`, `ci`, `description`, `security`, `neighbors`), so failures can later be counted by kind.

```text
# Review: <REPO>#<PR> "<title>"
Skill version: 10
Rules version: <rules_version>
Reviewed commit: <full SHA>
Base: <target branch> at <full SHA>
Threat model: <attacker, what they control, what they must not gain> | no SECURITY.md path changed

## Criteria
| Rule or criterion | Category | Result | Where |
|---|---|---|---|
| <rule id from review_rules.yml> | <category> | PASS / MAJOR / MINOR / ADVISORY / N/A | <path:line> |
| What done looks like: <item> | issue | PASS / MAJOR | <path:line> |
| CI: <job name> | ci | PASS / MAJOR | <job link> |
| Files in reading order match the diff | description | PASS / MAJOR | <pull request body> |

## Findings
### MAJOR 1: <one line>
`<path:line>`. What happens: <...>. Why it matters: <rule id and its `why`, or the CONTRIBUTING list item>. Fix: <...>. Verified: <command or CI job and result> | unverified.
### MINOR 1: <one line>
`<path:line>`. <what, why, fix>.
(Write "None" under Findings when there are none.)

## Advisory (will start blocking)
### ADVISORY 1: <one line>
`<path:line>`. <rule id and its `why`, or the CONTRIBUTING item>. Becomes enforced when: <becomes_enforced_when>. Fix: <...>.
(Write "None" when there are none.)

## Verified and unverified
- Verified: <command or CI job: result>
- Unverified: <claim: why it was not run>

## Never a MINOR
- <each item of CONTRIBUTING's list>: applies: yes (<finding>) | no

Decision: APPROVED | NEEDS CHANGES
Advisory: <n>
Verdict: MAJOR: <n>, MINOR: <n> (head <full SHA>)
```

The Verdict line is always the last line, and nothing follows it. `Advisory: <n>` counts the entries under "Advisory (will start blocking)"; advisory entries never count as MAJOR or MINOR. Decision is NEEDS CHANGES whenever MAJOR is above 0, and APPROVED otherwise, whatever the Advisory count.
