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

1. We acknowledge the report within 7 days and confirm or decline it, with a severity, within 14 days.
2. We fix it in private, with a spec that fails on the parent commit and passes with the fix.
3. The fix ships in one release, together with any related fixes found while working on it, within 90 days of the report (sooner when it is critical or being exploited). The advisory and a CHANGELOG entry are published with that release, and we request a CVE for confirmed issues.
4. We credit you in the advisory and the CHANGELOG, unless you would rather stay anonymous.

## Supported versions

| Version | Security fixes |
|---|---|
| 2.0 beta line (`v2-dev`) | yes, in the next beta release |
| 1.x (`master`) | no; upgrade to Amber V2 |

## Paths that always get a maintainer's review

A pull request that changes any of these gets a review from a maintainer, whoever wrote it and however small it is:

- Sign-in and authentication helpers
- Sessions and session stores
- Cookies, including signing and encryption
- CSRF protection
- CORS
- WebSockets and channels
- Encryption and key handling (`FileEncryptor`, message verifiers, Beryl usage)
- The mailer
- Configuration loading (environment files, `AMBER_*` overrides, secrets)
- Build and release scripts, CI workflows, and the Dockerfile
- Dependency changes (`shard.yml`, `shard.lock`)

## How trust works here

Trust comes from changes that were reviewed and proven in CI, not from who wrote them or for how long. Every pull request, from a first-time contributor or from a maintainer, gets the same checks: new specs must fail on the parent commit (the CI check for this arrives in a follow-up pull request; until then the reviewer runs it), dependencies stay pinned to exact versions with checksums, CI actions stay pinned to commit SHAs, and the paths above get a maintainer's review. A report or a "passes on my machine" from anyone counts as unverified until CI shows it.
