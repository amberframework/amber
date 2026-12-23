---
name: prepare-pull-request
description: Load when your change to amberframework/amber is written and its specs pass, and you are about to write the pull request description, record decisions, attach evidence or get the branch ready for review. It fills every section of the pull request template from the diff, writes decision records, runs the new specs on the parent commit, builds the boundary table and covers the git steps. Run pre-review after it.
---

# prepare-pull-request

Skill version: 5
Stage 2 of 5: take-work, prepare-pull-request, pre-review, code-review, re-review.
The author runs it. Its fail-on-parent run (step 6) is the one later stages point to.

## Reads

- The diff and commits against the remote target branch (step 2), and the full text of every changed file.
- The issue: take-work step 1's command, for "What done looks like" and the item you took.
- `.github/pull_request_template.md`: every `## ` heading, in order, and the comment under each.
- `docs/decisions/README.md`: "When to write one", "Where records live" and "The shape".
- `docs/contributing/review_rules.yml`: the top-level `rules_version` (`grep -m1 '^rules_version:'`); for each rule, `id`, `title`, `applies_to` and `exceptions` (an exception you rely on is named under Scope or in a decision record); and `examples.good` of the four `amber-review/boundary-*` rules, for the spec context names `at the boundary: ...` and `just past the boundary: ...`.

## Steps

```sh
REPO=amberframework/amber; N=1234; PR=5678   # issue and pull request numbers
SCRATCH=${TMPDIR:-/tmp}/amber-$N; mkdir -p "$SCRATCH/evidence"
UPSTREAM=$(git remote -v | awk '/amberframework\/amber(\.git)? \(fetch\)/{print $1; exit}')   # the remote that is amberframework/amber
```

`UPSTREAM` names your remote for amberframework/amber (in a fork it is often `upstream`, and `origin` is your fork). Fetch and compare against `$UPSTREAM/v2-dev`; push only to your own branch. You build and run your own code here; that is safe because it is yours.

1. Run take-work steps 1 to 4 again. When someone else has claimed the issue or opened a pull request for it since, stop and ask on the issue. Write the question to `question.md`; the command is `gh issue comment $N -R $REPO --body-file question.md`. Ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing.
2. Fetch, then compare only against the remote target branch:
   ```sh
   git fetch $UPSTREAM
   BASE=$(git merge-base $UPSTREAM/v2-dev HEAD)
   git log --oneline $UPSTREAM/v2-dev..HEAD
   git diff --stat "$BASE" HEAD
   ```
   A local `v2-dev` can be far behind; its diff then shows other people's work as yours.
3. Before any reviewer has commented, rebase onto the target and push your own branch:
   ```sh
   BRANCH=$(git branch --show-current)
   [ "$BRANCH" != v2-dev ] || { echo "on v2-dev; stop"; exit 1; }
   git rebase $UPSTREAM/v2-dev && crystal spec
   git push --force-with-lease origin HEAD:"$BRANCH"
   ```
   Once a reviewer has commented, resolve drift with a merge instead, so their comments keep their place: `git merge $UPSTREAM/v2-dev`, run `crystal spec`, then `git push origin HEAD:"$BRANCH"`. Rebase or force-push only your own branch. The push changes the pull request: ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing.
4. Check every commit. Stage files by name (`git add src/amber/x.cr spec/amber/x_spec.cr`), never `git add -A` or `git add .`; `git status --short` lists nothing you did not mean to commit. Each subject says in plain words what changed and names the issue: `Refuse a page size of 0 in PageSize.new (#1234)`. No "wip" commits. Trailers that credit people or tools (`Co-authored-by:`) may stay. A subject to fix in a commit already pushed is reworded with step 3's rebase while no reviewer has commented, and left as it is after that.
5. Run the formatter and the suite: `crystal tool format --check` and `crystal spec`. Keep the last line of each output.
6. Run the new and changed specs on the parent commit, in a scratch worktree (never `git stash`: other sessions share the stash list):
   ```sh
   SPECS=$(git diff --name-only --diff-filter=AM "$BASE" HEAD -- 'spec/**/*_spec.cr')
   git worktree add "$SCRATCH/parent" "$BASE"
   for f in $(git diff --name-only --diff-filter=AM "$BASE" HEAD -- 'spec/**'); do
     mkdir -p "$SCRATCH/parent/$(dirname "$f")"; cp "$f" "$SCRATCH/parent/$f"; done
   (cd "$SCRATCH/parent" && shards install --frozen && crystal spec $SPECS) > "$SCRATCH/evidence/parent.txt" 2>&1
   crystal spec $SPECS > "$SCRATCH/evidence/branch.txt" 2>&1
   git worktree remove --force "$SCRATCH/parent"
   ```
   Classify each new or changed example: PROVES (an assertion fails on the parent and it passes on the branch), WEAK (the parent fails to compile or load before any assertion runs), NO EVIDENCE (passes on both), BROKEN (fails on the branch). Rewrite a NO EVIDENCE spec until it PROVES; fix every BROKEN one.
7. Build the boundary table; every new or changed behavior needs one, and a missing table or row blocks the merge (the boundary rules are `enforced`). One row per input the change accepts (parameter, setting, header, parsed value). Give the valid range, the source of the limit, the smallest and largest valid values, one step outside each with the exact error class and message asserted, and the spec `path:line` for each edge. Where an RFC or other published standard governs the input (HTTP fields, cookies, URIs, mail, WebSocket frames), take the limits from it and name the document and section in the source column; otherwise name the constant or setting that sets the limit. An input with no bound reads `no bound: <reason>`.
8. Attach evidence. Each number in the description (counts, timings, sizes) comes from a file in `$SCRATCH/evidence/` whose first line is the exact command that produced it. Before attaching a file, check it for paths on your machine, hostnames and secrets, and remove them. Attach each file to the pull request: drag it into a comment on the web, or run `gh gist create <file>` and link the gist (anyone with the link can read a gist). Attaching publishes the file: ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing. Write no path on your machine in the description. A result that ran only on your machine carries the words "unverified: ran locally" until CI shows it.
9. Write a decision record for each choice someone could later re-argue (the list under "When to write one"). Take the number after the highest one in `ls docs/decisions/` and in the open pull requests (each number names one record; `spec/amber/docs/decision_records_spec.cr` fails on a repeat), name the file `docs/decisions/NNNN-short-title.md`, fill every heading of "The shape", and commit it with the change.
10. Write the description. Copy every `## ` heading of `.github/pull_request_template.md` in order and fill each from the diff, writing `None` under a heading with nothing:
    - Issue: `Closes #N`, or the item of a multi-item issue.
    - Files in reading order: exactly the files of `git diff --name-only "$BASE" HEAD`, the file that explains the shape first, one line each.
    - Scope: one of the phrases in the template's comment.
    - Testing: the fail-on-parent block quotes the failing assertion lines from `parent.txt` and the summary line from `branch.txt`; then the boundary table from step 7.
    - Checklist: tick a box only when it holds; an unticked box names the gap after it.
    - Rules version applied: `review_rules.yml rules_version: <n>; prepare-pull-request skill version 5`.
11. Check the file list mechanically, then publish the description:
    ```sh
    git diff --name-only "$BASE" HEAD | sort > "$SCRATCH/diff_files.txt"
    gh api --method PATCH repos/$REPO/pulls/$PR -F body=@"$SCRATCH/pr_body.md" --jq .head.sha
    ```
    This REST call replaces the body and prints the head SHA; `gh pr edit --body-file` fails on gh 2.69 with a Projects (classic) error. It publishes the description: print `pr_body.md` and the command first. Ask first: show the person you work for the exact text and the command, and run it only after they say yes. Without a yes, keep the file and post nothing.
    Every path in `diff_files.txt` appears under Files in reading order, and no other path does. Then run pre-review. Mark the pull request ready (`gh pr ready $PR -R $REPO`) only after pre-review says READY, and only after the person you work for says yes to that command.

## Output

Two parts: this summary, then the description itself.

```text
prepare-pull-request result
Skill version: 5
Rules version: <rules_version>
Pull request: <REPO>#<PR> (draft | ready | merged)
Base: $UPSTREAM/v2-dev at <full SHA> (fetched <YYYY-MM-DD HH:MM> UTC); head <full SHA>
Branch update: rebased onto v2-dev | merged v2-dev at <full SHA> (under review)
Commits: <count>; every subject names #<N>: yes | no (<subjects that do not>)
Format and suite: <last line of each output> | not run: <reason>
Fail on parent: <k> PROVES, <k> WEAK, <k> NO EVIDENCE, <k> BROKEN | not run: <reason>
Boundary rows: <count> | none: <reason>
Decision records: <paths> | none needed: <reason>
Evidence files: <file name: exact command; ...> | none
Files in reading order match the diff: yes | no (<paths missing or extra>)

--- pull request description ---
<every ## heading of .github/pull_request_template.md, in order, each filled or "None">
```
