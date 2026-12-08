---
name: file-issue
description: Load before you open an issue in an amberframework repository. It searches for the same problem first, picks the issue form (bug, feature or change, task), fills every required field the way the form defines it, and shows the exact title and body to your person before anything is posted. Not for security problems (those go to private vulnerability reporting).
---

# file-issue

Skill version: 1
Before stage 1. It comes before take-work, prepare-pull-request, pre-review, code-review and re-review.
Run it once for each problem you want to report. Its output is the issue someone else will take.

## Reads

- The issue forms in `.github/ISSUE_TEMPLATE/`: `bug.yml`, `feature_or_change.yml`, `task.yml`. Read each field's `label`, `description` and `validations.required`, and the form's `labels`.
- `.github/ISSUE_TEMPLATE/config.yml`: where security reports and questions go.
- `.github/CONTRIBUTING.md`, "How work is stated": the four parts of a good issue.
- `SECURITY.md`, "Reporting a vulnerability".
- Open and closed issues and pull requests that may describe the same problem.

## Steps

```sh
REPO=amberframework/amber   # the repository the problem lives in
WORDS="session cookie expiry" # two to four words from the problem
```

1. Decide if it is a security problem. Ask: could someone read or change another user's data, get past a CSRF, CORS or session check, make Amber use more memory or work than its limits allow, run code, or learn a secret? If yes, stop. Report it through private vulnerability reporting (`https://github.com/$REPO/security/advisories/new`), as SECURITY.md says. Never in a public issue.
2. Search for the same problem, open and closed:
   ```sh
   gh issue list -R $REPO --state all --search "$WORDS" --json number,title,state,url
   gh pr list -R $REPO --state all --search "$WORDS" --json number,title,state,url
   ```
   Try two or three word sets. Read every result that looks close.
   - The same problem is already open: do not file. Add new facts to that issue as a comment instead (ask your person first, step 8).
   - A closed issue or merged pull request covers it: say so in your issue under "What we found", with its link. File only if the problem came back.
   - Related, not the same: link it under "What we found".
3. Keep it to one problem. Two defects make two issues. A list of five small fixes makes five issues, or one task with a checklist only when one change fixes them all.
4. Pick the form:
   - **Bug** (`bug.yml`, label `kind:bug`): Amber does something it should not, or fails to do what its docs say.
   - **Feature or change** (`feature_or_change.yml`, label `kind:enhancement`): Amber should do something new or different. An idea nobody has agreed to yet goes to Discussions first.
   - **Task** (`task.yml`, no label): docs, tests, CI, a refactor, a dependency update.
5. Fill every required field, in the form's order, with the form's labels as `###` headings. That is how GitHub renders a form, so a body you post with `gh` matches one filed in the browser. Start with `### Before you file` and each of the form's boxes ticked (`- [X] ...`), only when it is true. Rules for every field:
   - Short, plain sentences. One idea per line.
   - Name the exact type, method, file or setting. Use `path:line` when you know it.
   - Write facts you checked. Label anything you did not run as "not checked".
   - "What done looks like" is a checklist a stranger can tick: a spec that must pass, a behavior that must stay the same. Each line is one thing you can see or run.
   - When you cannot fill a required field yet, write "To be confirmed by a maintainer." Do not guess.
6. Write a title of at most 70 characters that names the symptom (bug), the change (feature) or the work (task). Start with the area: `Router: ...`, `CSRF pipe: ...`. No "Bug:" prefix; the label says that.
7. Fill the Output below and check it against the form once more: every required field has text, and the checkboxes in "Before you file" are true.
8. Show your person the exact title, body and command, and wait for their yes (AGENTS.md rule 7). Then post:
   ```sh
   gh issue create -R $REPO --title "<title>" --body-file issue.md --label "<label>"
   ```
   Without a yes, keep `issue.md` and post nothing. For a task, leave out `--label`.

## Worked examples

These are made up to show the shape. Their file lines are not real findings. The `### Before you file` section is left out to keep them short.

**Bug.** Title: `Router: a HEAD request to a GET route returns 404`

```markdown
### What is wrong
A HEAD request to a route defined with `get` returns 404. HTTP says HEAD must work wherever GET works.
### Where it applies
Amber::Router::Router, src/amber/router/router.cr
### Steps to reproduce
1. Define `get "/health", HealthController, :show`.
2. Run `curl -I http://localhost:3000/health`.
### Expected and actual behavior
Expected: 200 with no body. Actual: 404. Reproduces: every time.
### Versions
Crystal 1.22.1, Amber 2.0.0-beta.19, macOS 15.5
### What we found
None yet
### The open question
None
### What done looks like
- [ ] A spec sends HEAD to a GET route and gets 200 with an empty body.
- [ ] A HEAD request to a route with no GET still returns 404.
```

**Feature or change.** Title: `Session pipe: let an app set the cookie's SameSite value`

```markdown
### What should change, and for whom
An app that embeds Amber pages in another site needs `SameSite=None` on the session cookie. Today the pipe always writes `Lax`.
### Where it applies
Amber::Pipe::Session, src/amber/pipes/session.cr; docs/guides/configuration.md
### What we found
The value is fixed at src/amber/pipes/session.cr:41.
### The open question
**Should `None` require `secure: true`?** Browsers reject `SameSite=None` without it.
### What done looks like
- [ ] A setting `session.same_site` accepts `strict`, `lax` or `none`.
- [ ] A spec shows `none` without `secure` raises a configuration error.
- [ ] Upgrade note: no change for existing applications (the default stays `lax`).
```

**Task.** Title: `CI: run the example app's spec in its own job`

```markdown
### What to do, and why
No CI job runs examples/zero_link_app/spec/controllers/home_controller_spec.cr, so it can break unseen.
### Where it applies
.github/workflows/ci.yml
### What done looks like
- [ ] A CI job installs the example app's shards and runs its specs.
- [ ] The job passes on v2-dev.
```

## Output

```text
file-issue result
Skill version: 1
Repository: <REPO>
Searched: <word sets>; related: <#number state; ... | none>
Form: bug | feature or change | task
Label: kind:bug | kind:enhancement | none
Title: <at most 70 characters>
Body:
<every required field of the form, as ### headings, in the form's order>
Fields to be confirmed by a maintainer: <field names | none>
Posted: no, waiting for my person's yes | yes, <issue URL>
```
