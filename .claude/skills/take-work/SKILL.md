---
name: take-work
description: Load before writing any code for an issue in amberframework/amber, when you are about to pick up, claim or size that issue. It reads the issue, every comment and every pull request linked to it or naming its number, stops when someone else has claimed it, and produces the claim comment and the sizing table.
---

# take-work

Skill version: 6
Stage 1 of 5: take-work, prepare-pull-request, pre-review, code-review, re-review.
Run it once before any code, and run steps 1 to 4 again just before you open the pull request for review.

## Reads

- The issue: title, state, author, assignees, labels, body and every comment.
- Every pull request that names the issue number in its title or body, open, closed or merged, and every pull request the issue's timeline links.
- `.github/CONTRIBUTING.md`, two sections: "Claiming and releasing work" (the claim wording and the stale-claim rule) and "Sizing" (the numbered questions, the yes-count-to-points line, and the rubric version in that section's first paragraph).
- `docs/contributing/review_rules.yml`: the top-level `rules_version` only (the unindented line `rules_version: <n>`; `grep -m1 '^rules_version:'`). This stage applies no rule.
- The source files the issue names, to answer the sizing questions.

## Steps

Set these once. Amber V2 work targets the `v2-dev` branch.

```sh
REPO=amberframework/amber   # the issue's repository
N=1234                      # the issue number
UPSTREAM=$(git remote -v | awk '/amberframework\/amber(\.git)? \(fetch\)/{print $1; exit}')   # the remote that is amberframework/amber
```

`UPSTREAM` names your remote for amberframework/amber (in a fork it is often `upstream`, and `origin` is your fork). Fetch and compare against `$UPSTREAM/v2-dev`; push only to your own branch.

1. Read the issue and every comment:
   ```sh
   gh issue view $N -R $REPO --json number,title,state,author,assignees,labels,body,comments
   ```
   Use this JSON form. On gh 2.69, `gh issue view $N --comments` stops with a "Projects (classic) is being deprecated" error and prints nothing.
2. List every pull request that names the issue, then every one the timeline links:
   ```sh
   gh pr list -R $REPO --search "$N in:title,body" --state all --json number,title,state,isDraft,author,headRefName
   gh api repos/$REPO/issues/$N/timeline --paginate \
     --jq '.[] | select(.event=="cross-referenced") | .source.issue | "\(.number) \(.state) \(.user.login) \(.title)"'
   ```
   For each one found, read its body and files: `gh pr view <number> -R $REPO --json title,state,author,body,files,mergedAt`.
3. Decide whether the work is free. It is TAKEN when any of these holds:
   - someone else commented `/claim` or that they are taking it ("I can take this", "Taking this", "working on this") and has not released it since;
   - the issue has an assignee other than you, or the `claimed` label when the claim it records is not yours;
   - someone else's open pull request names it (`Closes #N`, `Fixes #N`, or the number in its title), or a merged one already fixes the item you would take;
   - the issue is closed.
   Write the quote, its author, its time and its link as the evidence.
   When it is TAKEN, stop: fill the Output with `Status: TAKEN`, write "not written: taken" for the claim and the sizing, and choose another issue.
   A quiet claim is still a claim. CONTRIBUTING's stale-claim rule says when a maintainer asks the holder and when the issue goes back to Ready; until a maintainer releases it, the work stays TAKEN. When the claim is older than that rule's first period and nobody has asked yet, write a question to `question.md` asking a maintainer to check the claim; the command is `gh issue comment $N -R $REPO --body-file question.md`. Ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing.
4. When the issue holds several items (a task list or numbered defects), name the one item you take, and apply step 3 to that item alone.
5. Size the work. For each question under "Sizing" in CONTRIBUTING.md, in its order, answer `yes`, `no` or `unknown`, with one piece of evidence: a quote from the issue, a `path:line` in the code, or a pull request number. Write `unknown` whenever nothing you read settles the question. Count the `yes` answers and map the count with CONTRIBUTING's yes-count-to-points line. Unknown answers are not counted; list them so a maintainer can settle them.
6. Sizing never stands in the way of a claim. At 8 or 13 points, post the claim with a proposed split in the same comment.
7. Write the claim comment in the exact words of the Output. Its first line is `/claim`, alone and as plain text, outside any quote or code block. A maintainer then assigns you or adds the `claimed` label. When a maintainer answers that someone else holds the issue, the work is TAKEN: stop as step 3 says. Name the branch `fix/<N>-<short-name>` for a defect and `feature/<N>-<short-name>` for anything else, where `<short-name>` is two to four lowercase words joined by hyphens.
8. Post the claim and the sizing as one comment, start the branch from the remote target, and open a draft pull request at your first commit:
   ```sh
   gh issue comment $N -R $REPO --body-file claim.md
   git fetch $UPSTREAM
   git switch -c fix/$N-short-name $UPSTREAM/v2-dev
   git add path/to/first_file.cr            # files by name, one by one
   git commit -m "<plain words for the change> (#$N)"
   git push -u origin fix/$N-short-name     # origin: your fork, or amber when you have write access
   gh pr create -R $REPO --draft --base v2-dev --title "<plain words for the change> (#$N)" --body "Closes #$N. Draft: work in progress."
   ```
   Every command in this step posts, pushes or opens something. Ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing. Print `claim.md` and each command for them first. When you only report, give the Output and post nothing.
9. Just before the pull request goes to review, run steps 1 to 4 again (prepare-pull-request step 1 points here). A new claim or pull request by someone else since step 1 goes to the issue as a question before anything else happens. Write the question to `question.md`; the command is `gh issue comment $N -R $REPO --body-file question.md`. Ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing.

## Output

Fill every line. Keep the headings and the table columns as written.

```text
take-work result
Skill version: 6
Rules version: <rules_version from docs/contributing/review_rules.yml>
Issue: <REPO>#<N> "<title>" (read <YYYY-MM-DD HH:MM> UTC)
Item taken: <the whole issue | the item's name>
Status: FREE | TAKEN
Evidence for status: <quote, author, time, link | "no claim, no assignee, no linked open pull request">
Pull requests found: <#number state author; ... | none>

Claim comment:
/claim
Taking this, branch `fix/<N>-<short-name>`. I will open a draft pull request with `Closes #<N>` at my first commit.

Draft pull request: gh pr create -R <REPO> --draft --base v2-dev --title "<title> (#<N>)" --body "Closes #<N>. Draft: work in progress."

Sizing:
| # | Question | Answer | Evidence |
|---|---|---|---|
| 1 | <question text as CONTRIBUTING.md words it> | yes / no / unknown | <quote, path:line, or #number> |
| ... one row per question ... |
Yes: <count>. Unknown: <count> (<question numbers>).
Sizing rubric v<version>: <points> points
```

When `Status: TAKEN`, write the shape below in place of everything after "Pull requests found":

```text
Claim comment: not written: taken
Draft pull request: not written: taken
Sizing: not written: taken
```
