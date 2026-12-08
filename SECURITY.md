# Security policy

Amber reads requests from people you have never met: headers, cookies, bodies, uploads and WebSocket frames. A way to read or change another user's data, get past a CSRF, CORS or session check, make Amber do more work or hold more memory than its limits allow, run code or commands, or learn a secret is a security bug, and we want to hear about it.

## Reporting a vulnerability

Report it privately through [GitHub's private vulnerability reporting](https://github.com/amberframework/amber/security/advisories/new) (the **Report a vulnerability** button on the Security tab). The report and its discussion stay private between you and the maintainers.

Keep the details in that private report until the fix is released. Discuss the problem in public issues, pull requests and chat only after the advisory is published.

## What a report should contain

- The Amber version or commit, the Crystal version, and the operating system.
- The setting or pipeline involved (for example which pipes are plugged, `server.trusted_proxies`, the session store).
- The smallest request, program or spec that shows the problem, and what happens against what should happen.
- What an attacker needs (an account, a position on the network, a value they can guess) and what they gain.

A failing spec that runs under `crystal spec` is ideal.

## What happens next

1. We aim to acknowledge a report within 7 days and to confirm or decline it, with a severity, within 14 days.
2. We fix it in private, with a spec that fails on the parent commit and passes with the fix.
3. We aim to ship the fix in one release, together with any related fixes found while working on it, within 90 days of the report (sooner when it is critical or being exploited). When we cannot meet a date, we say so in the advisory and give a new one. The advisory and a CHANGELOG entry are published with that release, and we request a CVE for confirmed issues.
4. We credit you in the advisory and the CHANGELOG, unless you would rather stay anonymous.

## Supported versions

| Version | Security fixes |
|---|---|
| 2.0 beta line (`v2-dev`) | yes, in the next beta release |
| 1.x (`master`) | no; upgrade to Amber V2 |

## Paths that always get a maintainer's review

A pull request that changes a file matching any of these paths, whoever wrote it and however small it is, merges only with the recorded approval of a maintainer of the framework, as listed in [MAINTAINERS.md](MAINTAINERS.md). The approval is an approving GitHub review of the head from a listed maintainer. When the author is a listed maintainer who wrote the change by hand, or an agent working under a maintainer's account, that maintainer records the approval as a comment on the pull request that names the reviewed head SHA, alongside an independent review of that head. A maintainer's own hand-written change is approved the same way as their agent's. A maintainer may have their own agent, working under the maintainer's account, post the `Approved: <full head SHA>` comment after a fresh independent review of that head finds no MAJOR; the comment says an agent posted it on the maintainer's instruction. Each path exists in the repository; `**` means every file below that folder.

- `src/amber/pipes/session.cr`, `src/amber/router/session.cr`, `src/amber/router/session/**`, `src/amber/adapters/*session*`: sessions and session stores
- `src/amber/router/cookies.cr`, `src/amber/router/cookies/**`: cookies, including signing and encryption
- `src/amber/pipes/csrf.cr`, `src/amber/controller/helpers/csrf.cr`: CSRF protection
- `src/amber/pipes/cors.cr`: CORS
- `src/amber/websockets/**`: WebSockets and channels
- `src/amber/support/file_encryptor.cr`, `src/amber/support/message_encryptor.cr`, `src/amber/support/message_verifier.cr`, `src/amber/support/message_authentication.cr`: encryption and key handling
- `src/amber/tls.cr`: the HTTPS listener and the mailer's TLS
- `src/amber/support/trusted_proxies.cr`, `src/amber/pipes/client_ip.cr`, `src/amber/router/client_address.cr`: client addresses and trusted proxies
- `src/amber/mailer.cr`, `src/amber/mailer/**`: the mailer
- `src/amber/configuration.cr`, `src/amber/configuration/**`, `src/amber/environment.cr`, `src/amber/environment/**`: configuration loading, `AMBER_*` overrides and secrets
- `scripts/**`, `.github/workflows/**`, `.github/actions/**`, `.circleci/**`, `Dockerfile`, `Makefile`: build, release and CI, including the contributor-process workflows and the program they run
- `shard.yml`, `shard.lock`: dependencies
- `docs/contributing/review_rules.yml`, `.claude/**`, `AGENTS.md`, `CONTRIBUTING.md`, `.github/CONTRIBUTING.md`, `.github/ISSUE_TEMPLATE/**`, `.github/pull_request_template.md`, `SECURITY.md`, `MAINTAINERS.md`: the review process itself, because these files decide what blocks a merge
- `CLAUDE.md`, `.claude/skills/guides/**`, `docs/guides/**`, `.amber-lsp/**`, `shard.yml`'s `ai_docs` section, `spec/amber/ai_docs_distribution_spec.cr`: files that ship into every generated application (Minecart copies the first three into its assistant context, and amber-lsp reads `.amber-lsp/` from `lib/amber/`), and the spec that decides which assistant files ship. The application templates themselves live in amber_cli, not in this repository.

## How trust works here

Trust comes from changes that were reviewed and proven in CI, not from who wrote them or for how long. Every pull request, from a first-time contributor or from a maintainer, gets the same checks: dependencies stay pinned to exact versions with checksums, CI actions stay pinned to commit SHAs, and a change to the paths above merges only with a maintainer's recorded approval. New specs should also fail on the parent commit; that is advisory until its CI check arrives in a follow-up pull request, and until then the reviewer checks it by reading, or in a sandbox without credentials, and writes "not run" otherwise. A report or a "passes on my machine" from anyone counts as unverified until CI shows it.
