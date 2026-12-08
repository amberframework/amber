# 0001. The pull request gates are commit statuses set by a workflow that runs v2-dev's code

Date: 2026-12-08. Pull request: the one that adds `.github/workflows/contributor-process.yml`. Issue: None (the project lead's request of 2026-12-08 to enforce the contributor process).

## What was chosen
Five gates (`contributor-process/description`, `issue-linked`, `issue-claimed`, `author-gate`, `maintainer-review`) run in one job of `.github/workflows/contributor-process.yml` on `pull_request_target` (opened, edited, synchronize, reopened, ready_for_review) and on pull request comments holding `/recheck`, a pre-review result or an approval, from the author, a member or a collaborator. The job checks out `v2-dev`, builds `scripts/contributing/bin/contributor_process.cr`, reads the pull request through the API, and sets each gate as a commit status on the pull request's head, pending first. Its token holds `statuses: write` and read access only.

## Why
- A gate a pull request can edit does not gate it. A `pull_request` workflow runs the pull request's own version of the workflow and its scripts, so a change could rewrite the check that judges it. `pull_request_target` and `issue_comment` run the default branch's workflow file, and the job checks out `v2-dev` only, so only merged code judges a pull request.
- None of the gates needs to build or run the pull request's code: they read its description, its comments, its file list, its reviews and the issues it links, all through the API.
- The author's gate and the claim change through comments and issue events, which do not re-run a pull request's checks. A commit status can be set on the head commit from any of these events, so one program sets all five the same way.
- Setting every status to pending before judging means a run that fails part way leaves the merge blocked, not passed.
- The changed files are read by commit (`GET /compare/v2-dev...HEAD`), never by pull request number, so a force-push during a run cannot put one commit's files behind another commit's status. GitHub lists at most 300 files there; at 300 the change needs a listed maintainer's approval.
- Statuses belong to a commit, so open pull requests that share a head are judged together, and a gate passes only when it passes for all of them. The cost: someone can open a copy of a contributor's commit and turn its gates red until a maintainer closes the copy.
- Each run costs API requests from one hourly allowance, so a description may close at most 10 issues, at most 3 pull requests on one head are judged, and only the people above can start a run by comment.
- A running job is never canceled, so a stream of events cannot keep an old status standing.

## Evidence
- `GET /compare/v2-dev...<SHA>?per_page=1` was tried on 2026-12-08 with the head of a pull request from a fork (#1628): it answered with every file. A comparison across many releases answered with exactly 300.
- GitHub documents that `pull_request_target` and `issue_comment` run in the context of the default branch, and that `GITHUB_SHA` for both is the default branch's last commit, not the pull request's head (Events that trigger workflows: https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows).
- GitHub's security guidance: workflows on these triggers must not check out code from pull requests they do not control, untrusted text goes through environment variables, and the token gets the least permission (Secure use reference: https://docs.github.com/en/actions/reference/security/secure-use).
- Commit statuses take `state`, `context`, `description` (GitHub keeps 140 characters) and `target_url`, set on a SHA (REST, commit statuses: https://docs.github.com/en/rest/commits/statuses).

## Rejected
- Check runs from `pull_request` jobs: the pull request controls the workflow that would judge it.
- A JavaScript action (`actions/github-script`): the project's tools are Crystal, standard library only; a pinned action would add a second runtime to audit.
- One combined status: five named statuses let a maintainer require each one, and tell a contributor exactly which step is missing.

## What would change it
GitHub offering a review-triggered event that can write statuses for pull requests from forks (then approvals would re-run the maintainer gate without `/recheck`), or a gate that needs to build the pull request's code (that gate belongs in the CI workflow, not here).
