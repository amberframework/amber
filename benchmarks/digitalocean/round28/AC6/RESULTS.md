# Round 28, card AC6: Amber against the average of five frameworks, TLS 1.3 on the smallest droplet

Plan: vault `agent_resources/plans/amber-capacity-2026-12-03/PLAN.md`, section 7 "AC6", section 8 ("average") and section 10 (paper trail). Run on 2026-12-04 on DigitalOcean nyc1, sessions `ac6-202612040626` through `ac6-202612040925`.

Every figure below comes from `AC6/combined.json` and `AC6/cross_framework_table.md`, which `harness/analyze_ac6.rb` wrote from the seven measured sessions. Paths are relative to `benchmarks/digitalocean/round28/`.

## Result

1. **CPU per request: Amber is below the peer median at all four bar cells (pass).** With its own TLS 1.3 server, Amber uses 28.2 µs per request at P0 with 16 connections, 38.0 µs at P0 with 256, 69.0 µs at P1 with 16 and 85.2 µs at P1 with 256. The peer medians are 78.0, 72.5, 149.7 and 121.0 µs, so Amber is 63.9%, 47.6%, 53.9% and 29.6% below them.
2. **Memory per busy connection at 256 connections: Amber is below the peer median (pass).** 95.5 KiB against 124.0 KiB at P0 (-23.0%), and 143.7 KiB against 177.8 KiB at P1 (-19.2%).
3. **Memory per idle connection: Amber is above the peer median (miss).** With 1,000 TLS connections held open and idle, each costs Amber 61.3 KiB of process memory against a peer median of 39.9 KiB (+53.9%). Node (28.1 KiB), Go (31.4 KiB) and Rails (39.9 KiB) hold an idle connection for less; Phoenix (82.4 KiB) and Kemal (84.0 KiB) for more. AC1 measured where Amber's 61 KiB goes: about 37 KiB is the plain-HTTP connection (36.7-39.4 KiB in AC1's plain cells), and about 24 KiB is Beryl's TLS state on top of it (24.1 KiB). Follow-up F1 below is the card that would close the gap.
4. **On the same droplets, Amber uses less CPU than every peer at P0; at P1, Go and Kemal use less.** Go: Amber +2.0% at P1 with 16 connections and +13.9% at 256. Kemal: Amber +4.5% and +16.9%. Amber is 18-37% cheaper than both at P0 on the same droplets, so the gap is in P1's body path (JSON decode, schema validation, 16.6 KB allocated per request). Against the pooled peer median Amber still passes at P1 (result 1).
5. **Throughput follows from CPU on one vCPU.** Amber's own front carries the most requests per second at P0: 33,659/s at 16 connections and 24,100/s at 256. At P1 it carries 13,785/s and 10,601/s; Go (14,629/s and 13,101/s) and Kemal (14,030/s and 11,347/s) carry more.
6. **Amber's replies are the smallest on the wire.** 182 bytes per reply at P0 and 320 at P1, measured at the target's network interface (TLS record overhead and TCP/IP headers included), against 195 and 333 for Go, the next smallest. Requests are the same bytes for every framework (229 and 552).
7. **The app `amber new --tls` generates passes the CPU bar at all four cells, passes busy memory at P0, and misses busy memory at P1 by 2.1% and idle memory by 45.7%.** CPU: 34.2, 44.9, 73.4 and 91.7 µs (-56.2%, -38.1%, -51.0%, -24.2% against the medians). Busy memory: 110.8 KiB at P0 (-10.7%), 181.6 KiB at P1 (+2.1%). Idle: 58.1 KiB (+45.7%). On the same droplets it costs 5.3% to 19.5% more CPU per request than bare Amber (section "Generated defaults").
8. **Behind Caddy, every framework's row is dominated by Caddy, and Amber passes on CPU but not on busy memory.** Amber behind Caddy: CPU 20.1-36.5% below the Caddy-row peer median at all four cells; busy memory 32.6% (P0) and 43.9% (P1) above it. Caddy itself spends 174-347 µs per request in Amber's row. The Caddy row is how many people deploy; it is not the PLAN 8 bar, which is each framework's own TLS server.
9. **Premium: AC6 measured no premium build; premium figures are future work.**

**Done-test** (PLAN section 7, AC6):

| Requirement | Status |
|---|---|
| A cross-framework table where each entry has its committed config, version and sha256 | Met. Section "Frameworks": each row names its committed directory, versions, the sha256 of its toolchain download and of the tarball the measured session ran. Full figures: `AC6/cross_framework_table.md`. |
| Each framework tuned per its own production guide (linked) | Met. Each `frameworks/<name>/README.md` lists every guide, what was applied, and the advice not applied with the reason; the links are in "Frameworks". |
| Amber's position against the median on CPU per request and memory per connection, at T1, C16 and C256 | Met. CPU: pass at all four cells. Busy memory per connection at 256: pass at P0 and P1. Idle memory per connection: miss (61.3 against 39.9 KiB). Memory per connection at 16 busy connections is not reported, for the reason in "Caveats". |
| The statement page and the Amber README section | Drafted, waiting for the owner's approval before anything is merged (PLAN-AC6 decision: public capacity text goes to Seth first). |
| amber_cli generator changes so `amber new` meets the statement as generated, enforced by `check_generated_defaults.rb` | Pending the defaults PRs (section "Generated defaults"): amberframework/amber#1506 (the server settings) and amberframework/amber_cli#96 (what `amber new` writes), which waits for an Amber beta containing #1506; the checker is on amber_release_benchmark `ac6-generated-defaults` at 9790068 (a repository with no remote, committed locally). The measured generated row was built before review changed the design (see that section). It misses the idle-memory bar, as bare Amber does (result 7). |
| Open-source and premium figures stated separately | Met: every figure here is open source; result 9 says what AC6 did for premium. |

## Sessions

| Session | Cells file | Harness commit | Rows | Runs kept | Droplet cost | Cleanup (`doctl` listing empty) |
|---|---|---|---|---:|---:|---|
| `ac6-202612040626` | `harness/cells/AC6-amber.json` | 8bc5857f | amber (own, Caddy) | 119/120 | $1.04 | yes |
| `ac6-202612040634` | `AC6-go-nethttp.json` | 8bc5857f | go-nethttp, amber own | 172/180 | $1.45 | yes |
| `ac6-202612040730` | `AC6-node-fastify.json` | a62de018 | node-fastify, amber own | 172/180 | $1.50 | yes |
| `ac6-202612040740` | `AC6-kemal.json` | c5a2a6f9 | kemal, amber own | 158/180 | $1.49 | yes |
| `ac6-202612040815` | `AC6-rails-puma.json` | fa1ef33a | rails-puma, amber own | 177/180 | $1.52 | yes |
| `ac6-202612040917` | `AC6-phoenix-bandit.json` | 4bcf3a56 | phoenix-bandit, amber own | 149/180 | $1.55 | yes |
| `ac6-202612040925` | `AC6-amber-generated.json` | dbec69cb | amber-generated, amber own | 171/180 | $1.57 | yes |

Total: 1,200 measured runs, 1,118 kept, 82 excluded (section "Exclusions"); $10.12 of droplet time. `AC6/doctl-final-check.txt` is the account-wide `doctl compute droplet list --tag-name amber-capacity` after the last session (empty).

Each session ran 3 droplet pairs, 5 runs of 60 s per cell after a 15 s warmup, and put one framework beside Amber's own-front cells on the same droplets. Amber's own-front row therefore pools 7 sessions and 21 pairs (95-102 runs per cell); every other row has 3 pairs and 15 runs per cell before exclusions. The two smoke sessions, `ac6-202612040607` and `ac6-202612040653` (1 pair, short runs), checked the pipeline and are not in any table.

Machines per pair: target `s-1vcpu-512mb-10gb` (1 vCPU, 512 MB, $4/month), load generator `c2-8vcpu-16gb` (8 dedicated vCPUs), one `s-4vcpu-8gb-amd` calibration droplet per session, Ubuntu 24.04 image 255376831, a private VPC. The load generator is a different size from AC1's and AC5's: see "Caveats".

## Frameworks

Every row runs the same workload: Round 27's 1,000 filler routes plus the measured endpoints, P0 (GET on a filler route, 200 `text/plain` "unused") and P1 (POST of the 257-byte schema JSON, decoded into a typed record, validated by `RequestContract`'s rules, 200 `application/json`, 422 on a bad body). `frameworks/smoke.rb` checked every row on every pair before its first run: P0 and P1 byte for byte against Amber's captured reference (`frameworks/reference/amber-reference.json`), every bad P1 answered 422, TLS 1.2 refused, TLS 1.3 negotiated with `TLS_AES_128_GCM_SHA256` and X25519 (`AC6/<session>/smoke/`). Request logging is off everywhere, production mode on.

| Row | Committed config | Versions | Pinned toolchain download (sha256) | Tarball the session ran (sha256) | Process model | Production guides applied |
|---|---|---|---|---|---|---|
| amber | `benchmarks/schema_contract_http_server.cr`; `harness/cells/AC6-amber.json`; compiler pins `harness/tools.lock.json` (`compilers.D-new`) | crystal-alpha 1.22.3-incremental-8_2 (LLVM 21.1.8), Beryl 0.2.5 TLS through `amber/tls` | Homebrew tap `crimson-knight/homebrew-agent-crystal` at 258b7e67, brew f0d978b3, homebrew-core 47c8ff00 (Homebrew refuses a bottle whose sha256 differs from its formula) | binary `schema_contract_http_server-dnew` `da32711c1b67691a783f761f697270109ea27850878097cffc19fa6e6029531b`, byte-identical in all 9 sessions | 1 Crystal process; build `--release --mcpu=x86-64-v2 -Dbenchmark_diagnostics -Dbenchmark_tls_beryl` | AC1's D-new configuration (`AC1/RESULTS.md`) |
| amber-generated | `frameworks/amber-generated/` (`framework.json`, `build.sh`, `run.sh`, `drop_in/`, `app/shard.lock`) | Amber 2.0.0-beta.17 at 6f49f147 (`bench/round28-ac6-defaults`), amber_cli c01ca63, crystal-alpha 1.22.3-incremental-8_2 | amber_cli source `1399dba256af12d0ad031fd8660647fdf3226d6a97300312298c89ab6fd2c831` | `2b336a303b081721124e40a20c70a069db9f90df61e1be63ff3118123441649b` | 1 Crystal process, at most 3,000 connections | [Amber V2 configuration guide](https://github.com/amberframework/amber/blob/6f49f14768f9cacfcda6b529979f91530da63386/docs/guides/configuration.md), [crystal build](https://crystal-lang.org/reference/latest/man/crystal/index.html) |
| go-nethttp | `frameworks/go-nethttp/` (`main.go`, `go.mod`) | Go 1.27.4, net/http and crypto/tls | `7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840` (go1.27.4.linux-amd64.tar.gz) | `b1324af2c52b5b5fd02775000fc62aa81a46fe004e9daca8129d74fcc770a26a` | 1 Go process, GOMAXPROCS default | [net/http Server](https://pkg.go.dev/net/http#Server), [crypto/tls Config](https://pkg.go.dev/crypto/tls#Config), [Go GC guide](https://go.dev/doc/gc-guide), [Go security best practices](https://go.dev/doc/security/best-practices) |
| node-fastify | `frameworks/node-fastify/` (`server.js`, `package-lock.json`) | Node 26.14.0, Fastify 5.12.8 | `a7fa9204c3f21869de0e3e6658ad8fbd119ade99de373d5791c3b72a7f34341c` (node-v26.14.0-linux-x64.tar.gz) | `2424a172808c57ed8cdfb3af579893796c2d7ecd8549ad6f88537dc65cc29290` | 1 Node process, `NODE_ENV=production`, logger off | [Fastify recommendations](https://fastify.dev/docs/latest/Guides/Recommendations/), [validation and serialization](https://fastify.dev/docs/latest/Reference/Validation-and-Serialization/), [Node in production](https://nodejs.org/en/learn/getting-started/nodejs-the-difference-between-development-and-production), [npm ci](https://docs.npmjs.com/cli/v11/commands/npm-ci), [node:tls](https://nodejs.org/api/tls.html) |
| rails-puma | `frameworks/rails-puma/` (`app/Gemfile.lock`, `app/config/puma.rb`, `app/config/environments/production.rb`) | Ruby 4.0.9 with YJIT, Rails 8.1.4.1 (API), Puma 8.1.4 | `a8057adb39f51ad6dc3106237504c93dd792bb515837b4fe7817ae21ed7e51f4` (ruby-4.0.9.tar.xz) | `e21586aa35f2416ef49245c3620195bdfe1d516d023d4b69e929f15455c4590f` | 1 Puma process (single mode) x 3 threads, YJIT on, jemalloc | [Rails tuning for deployment](https://guides.rubyonrails.org/tuning_performance_for_deployment.html), [Rails 8.1.4.1 generated Dockerfile](https://github.com/rails/rails/blob/v8.1.4.1/railties/lib/rails/generators/rails/app/templates/Dockerfile.tt), [Puma deployment](https://github.com/puma/puma/blob/v8.1.4/docs/deployment/README.md), [Puma ssl_bind](https://github.com/puma/puma/blob/v8.1.4/README.md#binding-tcp--sockets), [YJIT](https://docs.ruby-lang.org/en/4.0/yjit/yjit_md.html) |
| phoenix-bandit | `frameworks/phoenix-bandit/` (`app/mix.lock`, `app/config/`, `app/rel/vm.args.eex`) | Erlang/OTP 29.1.3, Elixir 1.20.5, Phoenix 1.8.17, Bandit 1.15.0 | `44d8ee7f0964537ddb328fe2f6307d3338c3fdd1b2826938d490907771ba70d2` (otp_src_29.1.3.tar.gz) | `9872dfcc72f477bc69ee9318e1af1a46fc9dcb324934e1a8453a1f7195acafaf` | 1 BEAM process, 1 scheduler, busy-wait off, 100 acceptors | [Phoenix deployment](https://hexdocs.pm/phoenix/1.8.17/deployment.html), [Phoenix releases](https://hexdocs.pm/phoenix/1.8.17/releases.html), [Bandit](https://hexdocs.pm/bandit/1.15.0/Bandit.html), [erl flags](https://www.erlang.org/doc/apps/erts/erl_cmd.html) |
| kemal | `frameworks/kemal/` (`src/`, `shard.yml`, `shard.lock`) | stock Crystal 1.22.3, Kemal 1.15.0, OpenSSL TLS (libssl3) | `a4dafcc638cb4581c77d711180f1116a9f41b420c071b7fc61cdc35381546ab5` (crystal-1.22.3-1-linux-x86_64.tar.gz) | `a708b2dc778d68fd24280d01514444c6cc378fbefcfee521a1aa9072b76ed700` | 1 Crystal process, `KEMAL_ENV=production` | [Kemal guide](https://kemalcr.com/guide/), [Crystal performance](https://crystal-lang.org/reference/latest/guides/performance.html), [crystal build](https://crystal-lang.org/reference/latest/man/crystal/index.html) |
| caddy (front for the Caddy row) | `frameworks/caddy/Caddyfile` | Caddy 2.11.9 (official release binary) | `5b8cb7faf8726a2028ad96a66e54e6e81e8f361bc6175e5d22bbd997cc5177fb` (caddy_2.11.9_linux_amd64.tar.gz) | per session; `751f0e00e0fc171c18f71b28d780a143a061b0caf8c38c13fccb919480cd6485` in `ac6-202612040626` (the others are in each `session/session.json`) | 1 Caddy process, TLS 1.3, HTTP/1.1 to `127.0.0.1` with `X-Forwarded-Proto https` | [Keep Caddy running](https://caddyserver.com/docs/running), [reverse_proxy](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy), [tls](https://caddyserver.com/docs/caddyfile/directives/tls), [global options](https://caddyserver.com/docs/caddyfile/options) |

Every other pin (apt packages with archive sha256, Hex and gem checksums, shard archives) is in each `framework.json` under `pins`; a build fails closed on any mismatch. Each `build.json` (in `AC6/<session>/build/frameworks/<name>/`) records the tarball sha256 and the toolchain versions the build reported.

## Amber against the median of the five peers (the PLAN 8 bar)

Own TLS server, TLS 1.3, 1,002 routes. The peer median is the median of the five peers' medians; at 256 connections it counts four, because no Phoenix run at 256 connections on its own TLS server finished without client timeouts (see "Exclusions"). Including Phoenix's runs with their timeouts (251.2 µs at P0, 383.8 µs at P1) would raise the 256-connection CPU medians, so leaving it out makes the bar harder for Amber, not easier.

| Measure | Cell | Amber | Peer median (peers) | Amber against median | Bar |
|---|---|---:|---:|---:|---|
| CPU per request | P0, 16 conns | 28.2 µs | 78.0 µs (5) | -63.9% | pass |
| CPU per request | P0, 256 conns | 38.0 µs | 72.5 µs (4) | -47.6% | pass |
| CPU per request | P1, 16 conns | 69.0 µs | 149.7 µs (5) | -53.9% | pass |
| CPU per request | P1, 256 conns | 85.2 µs | 121.0 µs (4) | -29.6% | pass |
| Memory per busy connection | P0, 256 conns | 95.5 KiB | 124.0 KiB (4) | -23.0% | pass |
| Memory per busy connection | P1, 256 conns | 143.7 KiB | 177.8 KiB (4) | -19.2% | pass |
| Memory per idle connection | 1,000 held | 61.3 KiB | 39.9 KiB (5) | +53.9% | **miss** |

### Own TLS server, every framework

| Framework | P0 C16 µs | P0 C256 µs | P1 C16 µs | P1 C256 µs | P0 req/s C16 / C256 | P1 req/s C16 / C256 | Busy KiB/conn P0 / P1 (256) | Idle KiB/conn (1,000) | Wire out B/reply P0 / P1 (16) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| amber | 28.2 | 38.0 | 69.0 | 85.2 | 33,659 / 24,100 | 13,785 / 10,601 | 95.5 / 143.7 | 61.3 | 182 / 320 |
| amber-generated | 34.2 | 44.9 | 73.4 | 91.7 | 27,103 / 20,308 | 12,223 / 9,689 | 110.8 / 181.6 | 58.1 | 382 / 520 |
| go-nethttp | 44.5 | 50.8 | 66.3 | 74.7 | 21,577 / 19,233 | 14,629 / 13,101 | 60.0 / 60.0 | 31.4 | 195 / 333 |
| kemal | 34.1 | 48.0 | 67.2 | 79.6 | 27,548 / 18,902 | 14,030 / 11,347 | 174.5 / 215.2 | 84.0 | 219 / 357 |
| node-fastify | 78.0 | 94.2 | 149.7 | 162.5 | 11,135 / 9,355 | 5,774 / 5,383 | 73.5 / 140.5 | 28.1 | 244 / 382 |
| phoenix-bandit | 183.1 | n/a | 291.1 | n/a | 4,784 / n/a | 2,997 / n/a | n/a | 82.4 | 351 / 489 |
| rails-puma | 764.3 | 770.1 | 977.8 | 1,049.5 | 1,169 / 1,148 | 918 / 842 | 247.9 / 274.3 | 39.9 | 600 / 741 |

Ranges, p50 and p99 latency, peak memory, bytes in, and allocation per request for every cell are in `AC6/cross_framework_table.md`. Amber's GC heap allocation per request is 1,522 B at P0 and 16,581 B at P1 (16 connections), as in AC1; it is measured only for the Crystal workload server.

### Same droplets: Amber's own-front cells against each peer in that peer's session (CPU µs per request)

Same-droplet pairs remove host variance, which on this droplet size reaches about 1.5 times between pairs (AC1).

| Peer (session) | P0 C16 | P0 C256 | P1 C16 | P1 C256 |
|---|---|---|---|---|
| go-nethttp (`ac6-202612040634`) | 28.2 vs 44.5 (-36.7%) | 38.1 vs 50.8 (-25.1%) | 67.6 vs 66.3 (**+2.0%**) | 85.1 vs 74.7 (**+13.9%**) |
| kemal (`ac6-202612040740`) | 27.8 vs 34.1 (-18.4%) | 38.5 vs 48.0 (-19.8%) | 70.2 vs 67.2 (**+4.5%**) | 93.0 vs 79.6 (**+16.9%**) |
| node-fastify (`ac6-202612040730`) | 32.0 vs 78.0 (-59.0%) | 39.0 vs 94.2 (-58.6%) | 78.0 vs 149.7 (-47.9%) | 92.0 vs 162.5 (-43.4%) |
| phoenix-bandit (`ac6-202612040917`) | 27.1 vs 183.1 (-85.2%) | 37.0 vs n/a | 65.1 vs 291.1 (-77.7%) | 81.1 vs n/a |
| rails-puma (`ac6-202612040815`) | 28.1 vs 764.3 (-96.3%) | 38.6 vs 770.1 (-95.0%) | 68.7 vs 977.8 (-93.0%) | 86.8 vs 1,049.5 (-91.7%) |
| amber-generated (`ac6-202612040925`) | 29.0 vs 34.2 (-15.2%) | 37.6 vs 44.9 (-16.3%) | 66.6 vs 73.4 (-9.3%) | 87.1 vs 91.7 (-5.0%) |

Go and Kemal edge Amber at P1 on the same droplets. Kemal is a fair probe of where: it is Crystal too, serves TLS through OpenSSL (which costs Amber 5-21% more CPU than Beryl in AC1), and still uses less CPU than Amber at P1 while using more at P0. The difference therefore sits in what Amber does with a request body: the schema decode and validation path, which allocates 16.6 KB per request against 1.5 KB at P0, with the collector at 25-33% of profile samples in the P1 profiles (`AC6/ac6-202612040626/T1-amber-own-P1-C256-R1002/pair*-profile/perf.svg`). Follow-up F2.

### Behind Caddy

Caddy terminates TLS 1.3 and proxies HTTP/1.1 to the framework on loopback; CPU and memory include Caddy's process. The peer median counts all five peers here.

| Measure | Cell | Amber | Peer median | Against median | Caddy's own share of Amber's figure |
|---|---|---:|---:|---:|---:|
| CPU per request | P0, 16 | 203.3 µs | 320.1 µs | -36.5% | 174.4 µs |
| CPU per request | P0, 256 | 387.0 µs | 524.9 µs | -26.3% | 296.2 µs |
| CPU per request | P1, 16 | 324.9 µs | 451.0 µs | -27.9% | 232.2 µs |
| CPU per request | P1, 256 | 504.7 µs | 643.6 µs | -21.6% | 346.5 µs |
| Memory per busy connection | P0, 256 | 332.0 KiB | 250.5 KiB | **+32.6%** | |
| Memory per busy connection | P1, 256 | 371.0 KiB | 257.7 KiB | **+43.9%** | |

Behind Caddy at 256 connections, Amber's own process spends 85.7 µs per request at P0 (38.0 µs on its own TLS server) and allocates 47,440 B per request (1,538 B on its own server). That pattern fits Caddy opening new upstream connections instead of reusing them: Caddy's `reverse_proxy` keeps a limited pool of idle upstream connections per host by default, fewer than 256, and this run left the pool at its defaults (`frameworks/caddy/README.md`). Not proven here; follow-up F4.

## Generated defaults (pending the defaults PRs)

Status: pending amberframework/amber#1506 and amberframework/amber_cli#96; #96 waits for an Amber beta that contains #1506. The design after review: Amber's framework defaults keep `server.max_connections` at 0 (no limit) and gain the settings below as typed `server.*` keys; the app `amber new` generates writes the tuned values into its environment files, so the tuning lives in the generated app, where a developer sees and sizes it. `check_generated_defaults.rb` fails a generated app that lacks them.

The measured `amber-generated` row was built from amber_cli c01ca63 on Amber 6f49f147, before review. It ran with a 3,000-connection limit, the same value generated apps write under the new design, and without the keep-alive idle and request-head read timeouts, which review added afterward. Those timeouts do not touch the throughput cells (every connection is busy); in the idle cell they would close connections held longer than 60 s, so that cell measures what an idle connection costs while it is open. Evidence: vault `reports/amber-capacity-2026-12-03/AC6/defaults/` (full amber suite on the branch: 3,394 examples, 0 failures; amber_cli `spec/commands` and `spec/generators`: 342, 0 failures; the checker exits 0 on apps generated at c01ca63 for web, `--tls` and game, and exits 1 on apps generated at amber_cli main 671e2c5, naming each missing default).

| Default | Value | Where it lives | Number behind it |
|---|---|---|---|
| Connection limit | 3,000 per process in generated apps; Amber's framework default stays 0 (no limit) | Amber `server.max_connections`; `amber new` writes 3,000 into every environment file | AC1: an idle TLS connection on Beryl costs about 61 KiB (37 KiB plain); a 512 MB droplet has room for about 3,900-4,300; AC1's server was OOM-killed minutes after holding 4,500 |
| Open file limit | raised to the connection limit + 256 at start, when a limit is set | Amber `Amber::Server::RaiseOpenFileLimit` | systemd's soft limit of 1,024 would stop accepts near 1,000 connections |
| Keep-alive idle timeout | 60 s in generated apps | `amber new` writes it (#96, on the setting #1506 adds) | an idle keep-alive connection holds about 61 KiB (AC1, and 61.3 KiB here) until it is closed |
| Request-head read timeout | set in generated apps (value in #96) | `amber new` writes it (#96, on the setting #1506 adds) | a client that opens a connection and sends its request head slowly holds a connection slot and its memory |
| Listen backlog | 4,096 | Amber `server.listen_backlog`; amber_cli writes it | AC1: both listeners ran Crystal's 128, below PLAN 11a's 4,096 |
| TLS version | 1.3 only | Beryl through `require "amber/tls"`; `amber new --tls` adds the require | PLAN section 3 |
| Cipher preference | `TLS_AES_128_GCM_SHA256` first | Amber `server.ssl.cipher_suites`; `amber new --tls` writes it | AC1's tuned TLS settings |
| Key exchange preference | X25519 first | Amber `server.ssl.key_exchange_groups`; `amber new --tls` writes it | AC1 |
| Session tickets | 1 per full handshake | Amber `server.ssl.session_ticket_count`; `amber new --tls` writes it | AC1 (OpenSSL had sent two until AC1's first review) |
| TCP_NODELAY | on | Amber `server.tcp_nodelay` (existing) | AC1 |
| ALPN | `http/1.1` | Amber `Amber::TLS::LIST_OF_ALPN_PROTOCOLS` (existing) | AC1 |
| Collector pace, web app | divisor 0 (the collector's own, 3) | Amber `server.gc_free_space_divisor`; amber_cli writes 0 | AC5: divisor 1 costs 12-25 MiB, about 200-400 idle TLS connections on 512 MB, and was measured on a relay, not HTTP |
| Collector pace, game relay | `GC_FREE_SPACE_DIVISOR=1` | amber_cli `deploy/<game>-relay.service` | AC5: 60% fewer collections, p99 delivery 19-61% lower, for 12-25 MiB more |
| Relay open files | `LimitNOFILE=65536` | the same unit | one descriptor per player socket |
| Starting collector heap | 8 MiB | Amber `server.gc_initial_heap_mib`; amber_cli writes it (unchanged by AC6) | amber_cli's earlier lab measurement: under 20 MiB peak at 32 connections on page-cached, JSON and form-post routes |

**What the generated app costs against bare Amber.** On the same droplets (`ac6-202612040925`) the generated app uses 17.9% more CPU per request at P0 with 16 connections, 19.5% at P0 with 256, 10.2% at P1 with 16 and 5.3% at P1 with 256 (bare Amber 15.2%, 16.3%, 9.3% and 5.0% less). What the generated app adds on this path:
- the generated `lean_read` and `api` pipelines, each plugging `Amber::Pipe::Error` and `Amber::Pipe::SecurityHeaders`;
- the security headers themselves: 200 more bytes per reply on the wire (382 against 182 B at P0, 520 against 320 at P1), built, encrypted and sent on every request;
- the generated controller and routing path in place of the benchmark server's direct handlers.

The profiles do not single out one of these. The generated app's P1 profiles (`AC6/ac6-202612040925/T1-amber-generated-own-P1-C256-R1002/pair*-profile/perf.folded`) and bare Amber's (`AC6/ac6-202612040626/...`) show the same leaf functions in about the same shares (collector marking and allocation, Beryl's AES-GCM, socket reads and writes, the schema validator), and the generated app's stacks unwind about 9 frames deep against 15 for bare Amber, too shallow to attribute samples to the pipes. A per-pipe cost needs an experiment, not a profile: follow-up F3.

The generated app holds more memory at rest (28.0 MiB peak at P0 with 16 connections, against 13.5 MiB for bare Amber); its 8 MiB starting heap accounts for part of that. It holds an idle connection for slightly less (58.1 against 61.3 KiB).

## Exclusions

`harness/analyze.rb` excludes a run only for a recorded reason; each one is in its session's `summary.json` with the reason, and `combined.json` lists them per cell.

| Reason | Runs | Where |
|---|---:|---|
| Target CPU steal above 10% for more than 5 s | 46 | amber own reference 26 (spread over all 7 sessions), kemal own 9, amber-generated own 5, kemal behind Caddy 3, go-nethttp own 2, node-fastify own 1 (that run also had 14 client timeouts) |
| Client timeouts only | 35 | phoenix-bandit own at 256 connections: all 30 runs (P0 and P1); node-fastify own P1 at 256: 5 of 15 |
| Non-2xx reply | 1 | amber-generated behind Caddy, P0 at 256, `ac6-202612040925` pair 3 run 2: 31 of 67,880 replies were 502 from Caddy |

- **Phoenix at 256 connections on its own TLS server.** Every run timed out on some requests, so every run is excluded and the row reads n/a. P0: 15 runs, 102-513 timeouts each, 3,707 in all. P1: 15 runs, 1,080-1,452 each, 19,164 in all. Counting those runs anyway gives 3,475 req/s and 251.2 µs per request at P0, 2,301 req/s and 383.8 µs at P1 (`with_timeout_runs` in `combined.json`). The cause was not investigated (F5). Phoenix behind Caddy at 256 connections had no timeouts.
- **Node at 256 connections, P1.** 5 of 15 runs had 5-41 client timeouts (107 in all) and are excluded; the row stands on the other 10. With them, 5,325 req/s and 164.5 µs per request against 5,383 req/s and 162.5 µs without.
- **Phoenix behind Caddy, killed twice by the kernel for running out of memory.** On pairs 1 and 3 of `ac6-202612040917`, the BEAM process (about 100 MB anonymous plus 57 MB shared memory) was OOM-killed during the new-connection and handshake runs that follow a measured P0 run at 256 connections (10:29:59 and 10:44:29 UTC). The measured 60-second runs had completed with every reply 200. The harness recorded each death with its journal and the kernel's OOM lines (`AC6/ac6-202612040917/server_deaths-pair1.jsonl`, `-pair3.jsonl`) and started the server again before the next cell; no measured run is affected.
- **The 502 run.** No server death was recorded in that session, and the target's journal for that run was not kept, so the cause of the 31 replies is unknown. The other 14 runs of that cell had none.
- **Steal.** The amber reference cells ran in every session, so they met every busy host; their 26 exclusions are spread over all seven sessions, at most 7 in one session (`ac6-202612040740`, whose pair 1 had steal bursts of up to 57 s).
- **No run was excluded for the load generator.** Its highest one-second CPU reading in any kept run was 28.7%, against the 70% exclusion line.
- **Earlier attempts** are kept under `attempts/`: `AC6-sizes-unavailable-202612040544` (the planned load-generator size could not be created), `AC6-smoke-amber-only-202612040546` (harness check: smoke 17/17, idle 1,000 at 62 KB per connection, as AC1), `AC6-smoke-stale-helpers-202612040600` (framework helpers not yet committed). The smoke sessions `ac6-202612040607` and `ac6-202612040653` are under `AC6/`; their 54 packet samples are empty (header only), as `AC6/pcap_manifest.sha256` shows; every measured session's samples hold packets.

## Caveats

- **Busy memory per connection is measured at 256 connections only.** It is the median peak process-tree Pss during the runs, minus the median Pss of the same server freshly started and at rest, divided by 256. At 16 connections the collector's heap swings are larger than the connections' share: one peer's figure came out negative (Phoenix, -224,896 B), so the table reports n/a at 16 and the bar uses 256. The figure includes each in-flight request's working set, not only connection state; the idle cells measure connection state alone.
- **Idle memory per connection** is (process-tree Pss at 1,000 held TLS connections, each after a handshake and one GET, minus Pss at 0) / 1,000, median of 3 pairs. Every server kept all 1,000 connections open (`established_on_target` 1,000 on every pair). The whole-machine figure (drop in MemAvailable) is also in `combined.json`; AC1 showed that its starting reading is taken before memory settles after the warmup, so this report compares process figures only.
- **Process tree.** CPU per request is the cgroup `usage_usec` of every process in the server's systemd units (Caddy's unit included in the Caddy row), so worker processes, helper processes and runtime threads all count. Memory is Pss summed over the same processes.
- **The load generator is `c2-8vcpu-16gb`, not the Premium Intel size AC1 and AC5 used**: on 2026-12-04 those sizes could not be created in nyc1 (`attempts/AC6-sizes-unavailable-202612040544`). It has 8 dedicated vCPUs, which PLAN 11a.1 prefers, and its headroom is shown per run (28.7% at most). Amber's own-front figures match AC1's T1/D-new cells within host variance (P0 at 16 connections: 28.2 against 29.3 µs; idle: 61.3 against 60.8 KiB).
- **Pooled Amber against three-pair peers.** Amber's own-front row pools 21 pairs; each peer has 3. The same-droplet table is the comparison free of that difference.
- **One TLS library per framework.** Amber serves TLS through Beryl; Go through crypto/tls; Node, Rails and Kemal through OpenSSL; Phoenix through Erlang's `ssl`. Each is its framework's production TLS path, which is what the bar compares.
- **Phoenix offers HTTP/2 through ALPN; Amber, Go, Kemal and Caddy offer `http/1.1`.** oha speaks HTTP/1.1 to every server, so every measured run is HTTP/1.1.

## Predictions against results

| Prediction | Outcome |
|---|---|
| PLAN 8 and section 1: Amber beats the median of the five peers on CPU per request and memory per connection at T1, at 16 and 256 connections | CPU: holds at all four cells (30-64% below). Busy memory at 256: holds (19-23% below). Idle memory per connection: fails, 54% above. |
| H2 (PLAN 9): about 8 KiB per TLS connection once Beryl serves TLS | Fails, as AC1 found: Beryl adds about 24 KiB to a 37 KiB plain connection, 61.3 KiB in all here. |
| The generated app meets the statement as generated (PLAN 7 AC6, PLAN 12 lesson #20261107174251) | Holds for CPU at all four cells; misses busy memory at P1 by 2.1% and idle memory by 45.7%. |
| H6 (PLAN 9): one $4 droplet carries a few thousand co-op players | Refuted in AC5 (floor 200, median 300, best 600 players); carried into the statement unchanged. |

## Follow-ups

- **F1, idle connection memory (proposed card AC9).** Bring Amber's idle TLS connection from 61.3 KiB to the peer median (39.9 KiB) or below, measured by this cell (`T1-amber-own-idle-R1002`, 1,000 held). AC1's split points at two places: Beryl's 24 KiB per connection (its record buffers are AC1's first suspect) and the 37 KiB plain-HTTP connection (the connection fiber's stack and the HTTP server's IO buffers are where to look first). Node holds an idle TLS connection in 28.1 KiB and Go in 31.4 KiB, so the bar is reachable. Done-test: the idle cell at or below the peer median on three pairs, with the 256-connection CPU and busy-memory cells no worse.
- **F2, the P1 body path.** Profile and reduce what Amber spends between the parsed request and the reply at P1 (schema decode and validation, 16.6 KB allocated per request), against Kemal and Go on the same droplets. Done-test: Amber at or below Go and Kemal on the same-droplet P1 cells.
- **F3, the generated app's 5-20% CPU over bare Amber.** Measure each generated pipe's cost by removing one at a time in a generated app (SecurityHeaders, Error), and decide which security headers a JSON API reply needs (the 200 bytes per reply).
- **F4, the Caddy row's upstream connections.** Rerun the Caddy row with Caddy's upstream keep-alive pool sized for 256 connections and compare Amber's allocation per request and busy memory behind Caddy.
- **F5, Phoenix at 256 connections on its own TLS server.** Find why oha times out against Bandit's TLS listener at 256 connections (no timeouts behind Caddy) and whether a production setting the guides name removes it.
- **F6, premium figures.** AC6 measured no premium build; a premium row on these cells is future work.

## Reproduce one cell

From the amber repository at this branch's head, with `doctl` signed in to a DigitalOcean account:

```sh
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby round28.rb preflight
/usr/bin/ruby round28.rb session cells/AC6-go-nethttp.json   # Go's row beside Amber's own-front cells, 3 pairs, about 1.2 hours, about $1.50
/usr/bin/ruby analyze.rb ../AC6/<session id>
/usr/bin/ruby analyze_ac6.rb                                 # rewrites ../AC6/combined.json and ../AC6/cross_framework_table.md from every session under ../AC6
```

To rerun one cell only, copy a cells file, keep the one entry in `"cells"` you want (for example `{"framework": "amber", "front": "own", "transport": "T1", "routes": "R1002", "kind": "throughput", "payload": "P1", "connections": 256, "binary": "dnew", "dependency_chain": "D-new"}`), set `"pairs"` to 1, and commit it: `round28.rb` refuses to start while the harness, the frameworks or the workload source have uncommitted changes, so that every run names a commit. The session creates its droplets, builds every binary and framework from pinned, hash-checked sources, runs, and destroys its droplets in an `ensure` step; `round28.rb cleanup` destroys anything tagged `amber-capacity` by hand. A rerun should land inside the reported range for that cell; host variance between pairs reaches about 1.5 times on this droplet size.

## Paper trail

| Item | Where |
|---|---|
| Environment for every run | `AC6/<session>/<cell>/<run>/environment.json`; `AC6/<session>/session/session.json` (lock, droplets, prices, timeline, framework builds) |
| Raw tool output | each run folder: `load.json`, `cpu.json`, `tree.tsv`, `smaps.tsv`, `proc_stat.tsv`, `loadgen_proc_stat.tsv`, `sockstat.tsv`, `slab.txt`, `wire.json`, `per_connection.json`, `alloc.json` and `gc.tsv` (amber rows), `handshake/`, `full_handshake/`; idle cells: `idle.json`; profiles: `pair*-profile/perf.svg` and `perf.folded` |
| Scripts | `harness/round28.rb`, `harness/remote/`, `harness/analyze.rb`, `harness/analyze_ac6.rb`, `harness/cells/make_ac6_cells.rb`, `harness/cells/AC6-*.json`; each session's commit in the "Sessions" table |
| Frameworks | `frameworks/<name>/` and `frameworks/smoke.rb`; smoke output per pair in `AC6/<session>/smoke/` |
| Droplet creation and destruction | `session/session.json` `timeline`; `AC6/<session>/cleanup/doctl-after.txt`; `AC6/doctl-final-check.txt` |
| Packet samples | gzipped in the vault, `reports/amber-capacity-2026-12-03/AC6/pcaps/`; sha256 of each original in `AC6/pcap_manifest.sha256` |
| Generated defaults | pending amberframework/amber#1506 and amberframework/amber_cli#96; the measured row: Amber `bench/round28-ac6-defaults` (839f7747), amber_cli `ac6-generated-defaults` (c01ca63), amber_release_benchmark `ac6-generated-defaults` (9790068, local only); evidence in vault `reports/amber-capacity-2026-12-03/AC6/defaults/` |
