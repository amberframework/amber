---
name: re-review
description: Load when a pull request to amberframework/amber that already has a code-review result (a "Verdict - MAJOR, MINOR, head SHA" line) has new commits from its author and you are asked to review it again. It judges each open MAJOR fresh from only the finding and the relevant part of the delta, then reviews what the delta changed that no finding asked for, and ends with the same Verdict line naming the new head.
---

# re-review

Skill version: 5
Stage 5 of 5: take-work, prepare-pull-request, pre-review, code-review, re-review.
The reviewer runs it after the author pushes. It reuses code-review steps 1, 2, 4 to 10 and 12 to 13.

## Reads

- The earlier review: the old head, from its last line `Verdict: MAJOR: <n>, MINOR: <n> (head <full SHA>)`, each `### MAJOR n` finding with its full text, each `### MINOR n` heading, each `### ADVISORY n` finding with its full text and rule id, and its `Rules version:`. Find it among the pull request's reviews and comments (step 1), or in the file the reviewer kept.
- The delta: every commit from the old head to the new head, its diff, and for merge commits the conflict resolutions.
- CI on the new head: `gh pr checks $PR -R $REPO`.
- `docs/contributing/review_rules.yml`, `.github/CONTRIBUTING.md` and `SECURITY.md`: the same fields and sections code-review lists under Reads. Use the current `rules_version`; when it differs from the earlier review's, say so in the Output.

## Steps

```sh
REPO=amberframework/amber; PR=5678
UPSTREAM=$(git remote -v | awk '/amberframework\/amber(\.git)? \(fetch\)/{print $1; exit}')   # the remote that is amberframework/amber
```

As in code-review, rely on CI for build and spec results, and build or run the pull request only in a disposable container or VM with no credentials (compiling Crystal runs the pull request's macros).

1. Find the earlier review and its head:
   ```sh
   gh pr view $PR -R $REPO --json reviews,comments \
     --jq '[.reviews[], .comments[]] | map(select(.body | test("Verdict: MAJOR: "))) | last | .body' > old_review.md
   OLD=$(grep -o 'Verdict: MAJOR: [0-9]*, MINOR: [0-9]* (head [0-9a-f]\{40\})' old_review.md | tail -1 | grep -o '[0-9a-f]\{40\}')
   ```
   When the review was kept as a file, run the same `grep` on that file.
2. Record the new head and fetch, as code-review step 1: `NEW=$(gh pr view $PR -R $REPO --json headRefOid --jq .headRefOid)`, then `git fetch $UPSTREAM v2-dev "pull/$PR/head:pr-$PR"`. When `OLD` equals `NEW`, stop: nothing was pushed.
3. Map the delta:
   ```sh
   git log --oneline --first-parent $OLD..$NEW
   git diff --stat $OLD $NEW
   ```
   For each merge commit in that list (a merge of the target into the branch), read only how its conflicts were resolved: `git show --remerge-diff <merge SHA>`. Changes the merge brought in from the target were reviewed in their own pull requests; their effect on this change is checked in step 6.
4. Judge each open MAJOR fresh. For each one, start a new helper (a subagent or a new session on a strong model) and give it only:
   - the finding's full text, from its `### MAJOR n` heading to the next heading;
   - the part of the delta for the files the finding names: `git diff $OLD $NEW -- <files named in the finding>`, plus the current text of those files at `$NEW`.
   Give it no earlier review, no other finding and no author reply; a judge that reads its own earlier verdict anchors on it. Ask for one verdict:
   - RESOLVED: the delta fixes what the finding describes; say how, with `path:line`.
   - RESOLVED (PARTIAL): part is fixed; say what is missing and why the rest still holds.
   - STILL OPEN: the problem remains; quote the line that shows it.
   - CHANGED: the code moved so the finding no longer applies as written; restate the problem as it stands now, or say it is gone.
   A spec loosened or deleted to clear a finding does not clear it.
5. Verify the verdicts that decide the outcome as code-review step 9 does (at most two or three): first from CI on `$NEW`; then, only in the disposable sandbox code-review describes, run the spec the fix added on `$OLD` and on `$NEW` with prepare-pull-request step 6, using `$OLD` in place of `$BASE`, or run the failing input from the finding.
6. Review what the delta changed that no finding asked for: the author's own commits (`git log --first-parent --no-merges --format=%H $OLD..$NEW`, each read as `$c^..$c`) and the merge resolutions from step 3, never the whole `$OLD..$NEW` tree diff, which holds the target's history. Run code-review steps 4 to 7 on each, using the commit's parent as `BASE` and the commit as `HEAD_SHA`. Run code-review step 7 on every name the delta touches, including callers outside the delta: a push after review can call a method that does not exist, in a file the first review never saw. Check each merge resolution from step 3 the same way.
7. Re-judge each earlier MINOR under the current rules version: fixed, still there, or now MAJOR (a "Never a MINOR" item, per code-review step 10).
   Apply the enforced and advisory split of code-review steps 5, 6, 7 and 10 to everything in this re-review: a finding from a rule with `enforced_from: advisory`, or from an item CONTRIBUTING lists under "Starts blocking later", is ADVISORY, never MAJOR or MINOR. An earlier MAJOR whose rule is advisory under the current rules version is still judged fresh in step 4; when it is STILL OPEN, RESOLVED (PARTIAL) or CHANGED, it moves to "Advisory (will start blocking)" and does not count as MAJOR. The reverse also holds: an earlier ADVISORY entry whose rule is `enforced` under the current rules version (the boundary rules since rules version 8) is judged fresh like a MAJOR in step 4, and counts as MAJOR when it is STILL OPEN, RESOLVED (PARTIAL) or CHANGED. Cite `path:line` at `$NEW` (code-review step 8) and merge duplicates (code-review step 10).
8. Read CI on `$NEW` (`gh pr checks $PR -R $REPO`); a failed or missing job is MAJOR, as code-review step 6.
9. Count. Advisory = the entries under "Advisory (will start blocking)". MAJOR = STILL OPEN + RESOLVED (PARTIAL) whose missing part is a MAJOR + CHANGED that restate a live MAJOR + new MAJORs from steps 6 to 8, leaving out every finding step 7 made ADVISORY. MINOR = earlier MINORs still there + new MINORs.
10. Check the head again and write the Output, as code-review steps 12 and 13. Reply in each earlier finding's thread when the earlier review was posted as threads. Posting and replying are public: print each reply and its command, then ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing.

## Output

```text
# Re-review: <REPO>#<PR> "<title>"
Skill version: 5
Rules version: <rules_version> (earlier review: <its rules version> | not stated)
Earlier review: head <full old SHA>; Verdict: MAJOR: <n>, MINOR: <n>
Reviewed commit: <full new SHA>
Delta: <k> commits (<m> merges from the target), <f> files, <old short>..<new short>

## Earlier MAJORs, judged fresh
| MAJOR | Finding (one line) | Verdict | Evidence |
|---|---|---|---|
| 1 | <...> | RESOLVED / RESOLVED (PARTIAL) / STILL OPEN / CHANGED (ADVISORY when its rule is advisory now) | <path:line; spec; run or CI job> |

## What the delta changed that no finding asked for
| Change | Category | Result | Where |
|---|---|---|---|
| <file or name the delta touched; callers checked> | <category as in code-review> | PASS / MAJOR / MINOR / ADVISORY / N/A | <path:line> |

## Findings
### MAJOR 1: <one line>
`<path:line>`. What happens, why it matters, fix, verified or unverified (as code-review).
(Write "None" when there are none.)

## Advisory (will start blocking)
### ADVISORY 1: <one line>
`<path:line>`. <rule id and its `why`, or the CONTRIBUTING item>. Becomes enforced when: <becomes_enforced_when>.
(Write "None" when there are none.)

## Earlier MINORs
| MINOR | Now |
|---|---|
| <n: one line> | fixed / still there / now MAJOR |

## Verified and unverified
- Verified: <command or CI job: result>
- Unverified: <claim: why not run>

Decision: APPROVED | NEEDS CHANGES
Advisory: <n>
Verdict: MAJOR: <n>, MINOR: <n> (head <full new SHA>)
```

The Verdict line is always the last line, names the new head, and nothing follows it. Decision is NEEDS CHANGES whenever MAJOR is above 0, and APPROVED otherwise, whatever the Advisory count.
