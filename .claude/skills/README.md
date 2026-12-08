# Skills for each stage of a change

Five skills, one per stage. An agent loads the one for the stage it has reached; each names the files and rule fields it reads and ends with a fixed output shape, so a maintainer can see which skill produced a result, at which skill version and rules version.

| Stage | Skill | Who runs it | When | What it leaves for the next stage |
|---|---|---|---|---|
| 1 | [take-work](take-work/SKILL.md) | the contributor | before any code | the claim comment and the sizing table on the issue; a branch from `origin/v2-dev`; a draft pull request with `Closes #N` |
| 2 | [prepare-pull-request](prepare-pull-request/SKILL.md) | the author | the change is written and its specs pass | the description with every template section filled; decision records under `docs/decisions/`; evidence files with their commands; the fail-on-parent output for both commits; the boundary table |
| 3 | [pre-review](pre-review/SKILL.md) | the author | after prepare-pull-request, before asking for review | twelve checks, each PASS, FAIL, ADVISORY or N/A, an Advisory count, and READY or NOT READY (decided by the enforced checks only), posted as a comment; the pull request is marked ready only on READY |
| 4 | [code-review](code-review/SKILL.md) | a reviewer | the pull request is ready for review | a criteria table, MAJOR and MINOR findings with file and line, what was verified, the advisory findings that will start blocking, `Advisory: <n>`, and `Verdict: MAJOR: <n>, MINOR: <n> (head <SHA>)` |
| 5 | [re-review](re-review/SKILL.md) | the reviewer | the author pushed after a review | a fresh verdict per earlier MAJOR, a review of the delta, and the same Verdict line naming the new head |

The rules these skills apply live once, as data, in [`docs/contributing/review_rules.yml`](../../docs/contributing/review_rules.yml); claiming and sizing live in [`.github/CONTRIBUTING.md`](../../.github/CONTRIBUTING.md). A skill reads them and never restates them, and where two stages share a step, the later skill points to the earlier skill's step by number.

The skills help; CI on the pull request is the proof. They make a contributor's work cheaper and more consistent, and they let a reviewer start from the same facts the author had, but nothing depends on anyone having run them. Anything a merge needs to trust runs as a CI job on the pull request, where a maintainer controls it. The CI checks for new specs failing on the parent commit, every spec file running in some CI job, and a description whose sections and file list match the diff arrive in a follow-up pull request; until then the reviewer runs those steps and labels each result with where it ran. A result that ran only on someone's machine, whether a contributor's or a maintainer's, is labeled unverified until CI shows it.
