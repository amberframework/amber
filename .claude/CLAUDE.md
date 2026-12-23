# Changing Amber itself

Claude Code reads this file in a checkout of the amber repository. Applications never receive it: Minecart copies a dependency's `.claude/skills/`, `.claude/agents/` and `.claude/commands/` entries, its root `CLAUDE.md`, its `AGENTS.md`, the files listed under `ai_docs.include`, and its `.mcp.json`, and amber's `shard.yml` excludes the contributor skills and `AGENTS.md` from that copy.

- Read [AGENTS.md](../AGENTS.md) first; it holds the rules for every change to this repository.
- The contributing guide (claiming, sizing, review): [.github/CONTRIBUTING.md](../.github/CONTRIBUTING.md).
- The review rules, as data: [docs/contributing/review_rules.yml](../docs/contributing/review_rules.yml).
- Follow the skill for the step you are on (each is a Markdown file you read and follow; all six: [.claude/skills/README.md](skills/README.md)):
  - before you open an issue: [`.claude/skills/file-issue/SKILL.md`](skills/file-issue/SKILL.md)
  - before you write code for an issue: [`.claude/skills/take-work/SKILL.md`](skills/take-work/SKILL.md)
  - before you ask for review: [`.claude/skills/prepare-pull-request/SKILL.md`](skills/prepare-pull-request/SKILL.md), then [`.claude/skills/pre-review/SKILL.md`](skills/pre-review/SKILL.md)
  - when you review: [`.claude/skills/code-review/SKILL.md`](skills/code-review/SKILL.md), then [`.claude/skills/re-review/SKILL.md`](skills/re-review/SKILL.md) after each push

The root [CLAUDE.md](../CLAUDE.md) describes the framework, and applications receive it as reference.
