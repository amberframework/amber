# Working on Amber

Amber V2 is a web framework in Crystal. Work targets the `v2-dev` branch.
These nine rules apply to every change, from people and from agents.

Follow the skill for the step you are on; each is a Markdown file you read and follow:

| When | Skill to follow | File |
|---|---|---|
| Before you open an issue | file-issue | [`.claude/skills/file-issue/SKILL.md`](https://github.com/amberframework/amber/blob/v2-dev/.claude/skills/file-issue/SKILL.md) |
| Before you write code for an issue | take-work | [`.claude/skills/take-work/SKILL.md`](https://github.com/amberframework/amber/blob/v2-dev/.claude/skills/take-work/SKILL.md) |
| Before you ask for review | prepare-pull-request, then pre-review | [`.claude/skills/prepare-pull-request/SKILL.md`](https://github.com/amberframework/amber/blob/v2-dev/.claude/skills/prepare-pull-request/SKILL.md), [`.claude/skills/pre-review/SKILL.md`](https://github.com/amberframework/amber/blob/v2-dev/.claude/skills/pre-review/SKILL.md) |
| When you review a pull request | code-review, then re-review after each push | [`.claude/skills/code-review/SKILL.md`](https://github.com/amberframework/amber/blob/v2-dev/.claude/skills/code-review/SKILL.md), [`.claude/skills/re-review/SKILL.md`](https://github.com/amberframework/amber/blob/v2-dev/.claude/skills/re-review/SKILL.md) |

1. Read the issue, every comment on it, and every pull request linked to it or naming `#N`, before you start and again before you open your pull request; if someone has claimed it, pick another issue. [How](.github/CONTRIBUTING.md#before-you-start)
2. Claim the issue by commenting `/claim` on a line of its own (a workflow assigns you, or names who holds it), and open a draft pull request with `Closes #N` at your first commit. [How](.github/CONTRIBUTING.md#claiming-and-releasing-work)
3. Write code and specs to the review rules in [`docs/contributing/review_rules.yml`](docs/contributing/review_rules.yml): a golden test, boundary tests at both edges with the specific error asserted, doc comments and full type signatures on public code. [Rules](.github/CONTRIBUTING.md#how-review-works)
4. Fill every section of the [pull request template](.github/pull_request_template.md); write "None" in a section that has nothing. Five `contributor-process/...` statuses on the pull request tell you what is still missing; a person decides the merge. Read them with `gh pr checks N -R amberframework/amber`. [What they check](.github/CONTRIBUTING.md#how-each-step-is-checked)
5. CI on the pull request is the proof: a result that ran only on your machine is labeled unverified. [Why](.github/CONTRIBUTING.md#how-review-works)
6. Report security problems only through the private channel in [SECURITY.md](SECURITY.md); the fix and its credit go public with the release.
7. Before an agent posts, comments, pushes or opens anything (an issue comment, a pull request, a review, a gist, a push), it shows the person it works for the exact text and the command, and runs it only after they say yes. One exception: the approval comment of rule 9, which a maintainer's own agent may post on the maintainer's standing instruction.
8. A reviewer relies on CI for build and spec results. Build or run someone else's pull request only in a disposable container or VM that holds no credentials: compiling Crystal runs the pull request's macros.
9. A change to a path [SECURITY.md](SECURITY.md) lists as always reviewed merges only with the recorded approval of a maintainer of the framework, as listed in [MAINTAINERS.md](MAINTAINERS.md). The approval is an approving GitHub review of the head from a listed maintainer. When the author is a listed maintainer who wrote the change by hand, or an agent working under a maintainer's account, that maintainer records the approval as a comment on the pull request that names the reviewed head SHA, alongside an independent review of that head. A maintainer may have their own agent, working under the maintainer's account, post the `Approved: <full head SHA>` comment after a fresh independent review of that head finds no MAJOR; the comment says an agent posted it on the maintainer's instruction.

All six skills, with what each leaves for the next step: [.claude/skills/README.md](.claude/skills/README.md).

Commands (from the repository root):

```sh
shards install --frozen        # dependencies from the committed shard.lock
crystal spec                   # the whole suite
crystal tool format --check    # formatting
```
