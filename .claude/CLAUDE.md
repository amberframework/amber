# Changing Amber itself

Claude Code reads this file in a checkout of the amber repository. Applications never receive it: Minecart copies a dependency's `.claude/skills/`, `.claude/agents/` and `.claude/commands/` entries, its root `CLAUDE.md`, its `AGENTS.md`, the files listed under `ai_docs.include`, and its `.mcp.json`, and amber's `shard.yml` excludes the contributor skills and `AGENTS.md` from that copy.

- Read [AGENTS.md](../AGENTS.md) first; it holds the rules for every change to this repository.
- The contributing guide (claiming, sizing, review): [.github/CONTRIBUTING.md](../.github/CONTRIBUTING.md).
- The review rules, as data: [docs/contributing/review_rules.yml](../docs/contributing/review_rules.yml).
- The optional skills for each stage of a change: [.claude/skills/README.md](skills/README.md).

The root [CLAUDE.md](../CLAUDE.md) describes the framework, and applications receive it as reference.
