---
name: file-issue
description: Load before you open an issue in an amberframework repository. It searches for the same problem first, picks the issue form (bug, feature or change, task), writes a short body a person will open, puts the depth in a folded companion for agents, and shows the exact title and body to your person before anything is posted. Not for security problems (those go to private vulnerability reporting).
---

# file-issue

Skill version: 3
Before stage 1. It comes before take-work, prepare-pull-request, pre-review, code-review and re-review.
Run it once for each problem you want to report. Its output is the issue someone else will take.

An issue nobody opens has failed, however accurate it is. Write the body so a person can take it in at a glance, and put the depth in the companion at the end.

## Reads

- The issue forms in `.github/ISSUE_TEMPLATE/`: `bug.yml`, `feature_or_change.yml`, `task.yml`. Read each field's `label`, `description` and `validations.required`, and the form's `labels`.
- `.github/ISSUE_TEMPLATE/config.yml`: where security reports and questions go.
- `.github/CONTRIBUTING.md`, "How work is stated".
- `SECURITY.md`, "Reporting a vulnerability".
- Open and closed issues and pull requests that may describe the same problem.

## Steps

```sh
REPO=amberframework/amber   # the repository the problem lives in
WORDS="session cookie expiry" # two to four words from the problem
```

1. Pick the repository whose code has the problem, and set `REPO` to it. The `amber` command (`amber new`, `amber db`, `amber-lsp`) lives in `amberframework/amber_cli`, not here; the framework in `amberframework/amber`; TLS and crypto in `amberframework/beryl`; regular expressions in `amberframework/mica`. Work against Amber V2 (`v2-dev`); Amber 1.x (`master`) takes only problems that stop an existing app from compiling or running.
2. Decide if it is a security problem. Ask: could someone read or change another user's data, get past a CSRF, CORS or session check, make Amber use more memory or work than its limits allow, run code, or learn a secret? If yes, stop. Report it through private vulnerability reporting (`https://github.com/$REPO/security/advisories/new`), as SECURITY.md says. When that repository has private reporting turned off (`amber_cli` does today), report it through amber's: `https://github.com/amberframework/amber/security/advisories/new`. Never in a public issue.
3. Search for the same problem in `$REPO`, open and closed:
   ```sh
   gh issue list -R $REPO --state all --search "$WORDS" --json number,title,state,url
   gh pr list -R $REPO --state all --search "$WORDS" --json number,title,state,url
   ```
   Try two or three word sets. Read every result that looks close.
   - The same problem is already open: do not file. Add new facts to that issue as a comment instead (ask your person first, step 10).
   - A closed issue or merged pull request covers it: link it under "What we found". File only if the problem came back.
   - Related, not the same: link it under "What we found".
4. Keep it to one problem. Two defects make two issues. A list of five small fixes makes five issues, or one task only when one change fixes them all.
5. Pick the form:
   - **Bug** (`bug.yml`, label `kind:bug`): Amber does something it should not, or fails to do what its docs say.
   - **Feature or change** (`feature_or_change.yml`, label `kind:enhancement`): Amber should do something new or different. An idea nobody has agreed to yet goes to Discussions first.
   - **Task** (`task.yml`, no label): docs, tests, CI, a refactor, a dependency update.
6. Write the body in the form's order, with the form's labels as `###` headings. That is how GitHub renders a form, so a body you post with `gh` matches one filed in the browser. Start with `### Before you file` and each box ticked (`- [X] ...`), only when it is true. Then:
   1. **What is wrong.** The symptom a person would recognize, in two or three sentences.
   2. **Bug only:** steps to reproduce (numbered), expected result, actual result, and versions (Amber, Crystal, operating system), each under its own heading.
   3. **What we found.** A short list. Each line names a file and line (`src/amber/router/router.cr:64`) and what it does there.
   4. **The open question**, only when there is one. The question in bold on its own line, then one sentence on why it is the question.
   5. **What done looks like.** Checks a contributor can run, one per line. Each is a spec name or a command, with its expected result. Nobody else tests it later; these checks are the test.
   6. **Warning.** One trap that would burn whoever takes it.
   7. **Scope.** What the issue leaves out, and where the attachment is, if there is one.
   8. **For agents.** The companion: links, the evidence (logs, traces, line-by-line notes) and the decisions already made, so nobody re-argues them. Wrap it in `<details><summary>For agents: links, evidence and decisions already made</summary>` and `</details>`. When it runs past about 60 lines, attach a file and say so under Scope.
   Rules for every part: short, plain sentences, one idea per line; every type, method, file, setting and command marked as code; facts you checked, with anything you did not run labeled "not checked". Leave an optional heading out when you have nothing for it. When a required field cannot be filled yet, write "To be confirmed by a maintainer." Do not guess.
7. Leave sizing out. Whoever takes the issue sizes it with the take-work skill, and sizing never stands in the way of a claim.
8. Write a title of at most 70 characters that names the symptom (bug), the change (feature) or the work (task). Start with the area: `Router: ...`, `CSRF pipe: ...`. No "Bug:" prefix; the label says that.
9. Check the result: every required field has text; the part above "For agents" fits on one screen; every check under "What done looks like" is a spec or a command with an expected result.
10. Show your person the exact title, body and command, and wait for their yes (AGENTS.md rule 7). Then post:
   ```sh
   gh issue create -R $REPO --title "<title>" --body-file issue.md --label "<label>"
   ```
   Without a yes, keep `issue.md` and post nothing. For a task, leave out `--label`. The `kind:` labels exist only in `amberframework/amber`; in another repository, use the forms and labels that repository has (`gh label list -R $REPO`).

## Worked examples

These are made up to show the shape. Their file lines are not real findings. The `### Before you file` section is left out to keep them short.

**Bug.** Title: `Router: a HEAD request to a GET route returns 404`

```markdown
### What is wrong
A HEAD request to a route defined with `get` returns 404. HTTP says HEAD must work wherever GET works, so health checks that use HEAD fail.
### Steps to reproduce
1. Define `get "/health", HealthController, :show`.
2. Run `curl -I http://localhost:3000/health`.
### Expected result
200 with no body.
### Actual result
404, every time.
### Versions
Amber: 2.0.0-beta.19
Crystal: 1.22.1
Operating system: macOS 15.5
### What we found
- `src/amber/router/router.cr:64`: the lookup matches the request method exactly, so HEAD never finds a GET route.
### What done looks like
- [ ] `crystal spec spec/amber/router/router_spec.cr`: "answers HEAD on a GET route with 200 and no body" passes.
- [ ] `crystal spec spec/amber/router/router_spec.cr`: "returns 404 for HEAD on a POST-only route" passes.
### Warning
`Amber::Pipe::Static` answers HEAD on its own; a fix in the router must leave it alone.
### Scope
Leaves out OPTIONS, which is its own issue.
### For agents (optional)
<details><summary>For agents: links, evidence and decisions already made</summary>

- RFC 9110 section 9.3.2 (HEAD).
- Decided: HEAD reuses the GET action and drops the body; no separate `head` route helper.

</details>
```

**Feature or change.** Title: `Session pipe: let an app set the cookie's SameSite value`

```markdown
### What is wrong
An app that embeds Amber pages in another site needs `SameSite=None` on the session cookie. Today the pipe always writes `Lax`, so the embedded pages lose their session.
### What we found
- `src/amber/pipes/session.cr:41`: the value is fixed at `Lax`.
### The open question
**Should `none` require `secure: true`?**
Browsers reject `SameSite=None` without it, so allowing it alone ships a cookie that never sticks.
### What done looks like
- [ ] `crystal spec spec/amber/pipes/session_spec.cr`: "writes the configured SameSite value" passes for `strict`, `lax` and `none`.
- [ ] `crystal spec spec/amber/pipes/session_spec.cr`: "raises a configuration error for none without secure" passes.
- [ ] An app with no `same_site` setting still gets `SameSite=Lax`.
### Scope
Leaves out the CSRF cookie, which has its own setting.
```

**Task.** Title: `CI: run the example app's spec in its own job`

```markdown
### What is wrong
No CI job runs `examples/zero_link_app/spec/controllers/home_controller_spec.cr`, so it can break unseen.
### What done looks like
- [ ] `.github/workflows/ci.yml` has a job that runs `shards-alpha install --frozen && crystal spec` in `examples/zero_link_app`.
- [ ] That job passes on `v2-dev`.
```

## Output

```text
file-issue result
Skill version: 3
Repository: <REPO>
Searched: <word sets>; related: <#number state; ... | none>
Form: bug | feature or change | task
Label: kind:bug | kind:enhancement | none
Title: <at most 70 characters>
Body:
<the form's fields as ### headings, in the form's order, ending with the For agents companion when there is one>
Fields to be confirmed by a maintainer: <field names | none>
Posted: no, waiting for my person's yes | yes, <issue URL>
```
