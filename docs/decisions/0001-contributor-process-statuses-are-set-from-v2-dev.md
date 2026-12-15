Replaced in part by [0020](0020-contributor-process-runs-in-two-steps.md): pull request events now reach the job in two steps, not through `pull_request_target`.

# 0001. The contributor-process statuses are information, set by a workflow that runs v2-dev's code

Date: 2026-12-08. Pull request: the one that adds `.github/workflows/contributor-process.yml`. Issue: None (the project lead's request of 2026-12-08 to automate the contributor process).

## What was chosen
Five commit statuses (`contributor-process/description`, `issue-linked`, `issue-claimed`, `author-gate`, `maintainer-review`) tell a contributor what is still missing. They are information. Reviews and a maintainer's approval decide a merge, and a person makes that decision.

One job of `.github/workflows/contributor-process.yml` sets them. It runs on `pull_request_target` (opened, edited, synchronize, reopened, ready_for_review; an edit of the title alone is skipped) and on pull request comments holding `/recheck`, a pre-review result or an approval, from the author, a member or a collaborator. The job checks out `v2-dev`, builds `scripts/contributing/bin/contributor_process.cr`, reads the pull request through the API, and sets each status on the pull request's head. Its token holds `statuses: write` and read access only.

## What must be true before they become required
All three, each with a spec or a recorded test on GitHub:

1. **The test merge commit is judged against its first parent.** Today the changed files come from `GET /compare/v2-dev...HEAD`, which compares with one merge base. A head with two merge bases can undo a merged change that this comparison does not list. The check must read the pull request's test merge commit, confirm that its second parent is the judged head, and compare its first parent with it. With no test merge commit, `maintainer-review` does not pass.
2. **An API budget, with statuses set pending first.** One run can cost about 49 requests from an allowance of 1,000 an hour, so one person can use it up. A run must check what is left, and set the statuses pending and stop when too little remains. The pending writes must come before any other request, on every event. Today they do on a pull request event; on a comment event the program first reads the pull request to learn its head.
3. **A dedicated GitHub App is the required source.** A workflow in a pull request can create check runs with these five names, from the same GitHub Actions app. A small app of the project's own must set the statuses, be the expected source of each one, and keep its key out of reach of pull request code.

## Why
- A pull request must not change how it is judged. A `pull_request` workflow runs the pull request's own version of the workflow and its scripts. `pull_request_target` and `issue_comment` run the default branch's workflow file, and the job checks out `v2-dev` only, so only merged code sets these statuses.
- None of the checks needs to build or run the pull request's code: they read its description, its comments, its file list, its reviews and the issues it links, all through the API.
- The pre-review result and the claim change through comments and issue events, which do not re-run a pull request's checks. A commit status can be set on the head commit from any of these events, so one program sets all five the same way.
- The program sets every status to pending before it judges, so a run that stops part way shows "Checking..." and not an old answer. A run that cannot start, or that GitHub refuses for lack of allowance, leaves the old statuses standing.
- The changed files are read by commit, never by pull request number, so a force-push during a run cannot put one commit's files behind another commit's status. GitHub lists at most 300 files there; at 300 `maintainer-review` asks for a listed maintainer's approval.
- Statuses belong to a commit, so open pull requests that share a head are judged together, and a status passes only when it passes for all of them. The cost: someone can open a copy of a contributor's commit and turn its statuses red until a maintainer closes the copy.
- Each run costs API requests from one hourly allowance, so a description may close at most 10 issues, at most 3 pull requests on one head are judged, a title edit starts no run, and only the people above can start a run by comment.
- A running job is never canceled, so a stream of events cannot keep an old status standing.

## Evidence
- `GET /compare/v2-dev...<SHA>?per_page=1` was tried on 2026-12-08 with the head of a pull request from a fork (#1628): it answered with every file. A comparison across many releases answered with exactly 300.
- The two-merge-base case was run with git in a scratch clone on 2026-12-08, with Amber's own history: `git diff v2-dev...HEAD` listed 0 files, and the merge changed 8. It was not run on GitHub.
- The 49 requests are counted by reading the code: three pull requests on one head, each closing 10 issues. The drain and the look-alike check runs were not run.
- GitHub documents that `pull_request_target` and `issue_comment` run in the context of the default branch, and that `GITHUB_SHA` for both is the default branch's last commit, not the pull request's head (Events that trigger workflows: https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows).
- GitHub's security guidance: workflows on these triggers must not check out code from pull requests they do not control, untrusted text goes through environment variables, and the token gets the least permission (Secure use reference: https://docs.github.com/en/actions/reference/security/secure-use).
- Commit statuses take `state`, `context`, `description` (GitHub keeps 140 characters) and `target_url`, set on a SHA (REST, commit statuses: https://docs.github.com/en/rest/commits/statuses).

## Rejected
- Making the statuses required now: a status can show green that was not earned until the three points above hold.
- Check runs from `pull_request` jobs: the pull request controls the workflow that would judge it.
- A JavaScript action (`actions/github-script`): the project's tools are Crystal, standard library only; a pinned action would add a second runtime to audit.
- One combined status: five named statuses tell a contributor exactly which step is missing.

## What would change it
The three points above all holding (a new record then decides whether the statuses become required), GitHub offering a review-triggered event that can write statuses for pull requests from forks (then approvals would re-run `maintainer-review` without `/recheck`), or a check that needs to build the pull request's code (that check belongs in the CI workflow, not here).
