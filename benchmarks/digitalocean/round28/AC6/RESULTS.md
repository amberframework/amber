# Round 28, card AC6: Amber against the average of five frameworks, TLS 1.3 on the smallest droplet

Plan: vault `agent_resources/plans/amber-capacity-2026-12-03/PLAN.md`, section 7 "AC6", section 8 ("average") and section 10 (paper trail). Run on 2026-12-04 on DigitalOcean nyc1, sessions `ac6-202612040626` through `ac6-202612040925`. Review round 1 (3 MAJOR, 8 MINOR) is answered in this version. The raw files this page names (`summary.json`, `session.json`, every run folder) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

Every figure below comes from `AC6/combined.json` and `AC6/cross_framework_table.md`, which `harness/analyze_ac6.rb` writes from the seven measured sessions after `harness/analyze.rb` has read each one. Paths are relative to `benchmarks/digitalocean/round28/`.

**Two Amber rows.** The row of record is **Amber, as generated**: the app `amber new --tls` makes, with its generated pipelines, controllers and configuration, plus the two measured endpoints (`frameworks/amber-generated/`). It is a full framework stack, like each peer's, and every verdict, claim and summary below uses it. The second row, **Amber core (benchmark server, no pipes)**, is `benchmarks/schema_contract_http_server.cr`: Amber's router and schema path with an empty pipeline and a raw P0 handler. It shows what the core costs and is the same-droplet reference in every session; it is not what an Amber user runs.

**The generated row is to be re-measured with the final defaults after amber#1506 merges.** It was built from amber_cli c01ca63 on Amber 6f49f147, before review changed the defaults (section "Generated defaults"). A re-measure session follows once #1506 lands, and its numbers replace the generated row's numbers here; the places they go are marked "re-measure".

## Result

1. **CPU per request: Amber, as generated, is below the peer median at all four bar cells (pass).** 34.2 µs at P0 with 16 connections, 44.9 µs at P0 with 256, 73.4 µs at P1 with 16 and 91.7 µs at P1 with 256: 56.2%, 38.1%, 51.0% and 24.2% below the medians (78.0, 72.5, 149.7 and 121.0 µs). These are the stricter of the two medians described in item 2; counting Phoenix's timed-out runs, the 256-connection margins grow to 52.3% and 43.6%.
2. **Memory per busy connection at 256 connections: pass at P0, miss at P1.** P0: 110.8 KiB against 124.0 KiB without Phoenix (-10.7%) and 139.4 KiB with Phoenix's timed-out runs (-20.5%); the stricter verdict is a pass at -10.7%. P1: 181.6 KiB against 177.8 KiB without Phoenix (+2.1%) and 140.5 KiB with it (+29.2%); a miss either way, +29.2% by the stricter median. Every Phoenix run at 256 connections on its own TLS server had oha client timeouts, which the harness excludes under its client-error rule; PLAN 4 does not list that rule, the timeouts' cause is not investigated, and follow-up F5 takes it up.
3. **Memory per idle connection: miss.** With 1,000 TLS connections held open and idle, each costs the generated app 58.1 KiB against a peer median of 39.9 KiB (+45.7%). Node (28.1 KiB), Go (31.4 KiB) and Rails (39.9 KiB) hold an idle connection for less; Phoenix (82.4 KiB) and Kemal (84.0 KiB) for more. AC1 measured where Amber core's idle connection goes: about 37 KiB is the plain-HTTP connection (36.7-39.4 KiB in AC1's plain cells) and about 24 KiB is Beryl's TLS state (24.1 KiB). Follow-up F1 is the card that would close the gap.
4. **Amber core passes CPU and busy memory at P0, and misses busy memory at P1 and idle memory.** CPU: 28.2, 38.0, 69.0 and 85.2 µs (63.9%, 47.6%, 53.9% and 29.6% below). Busy memory at 256: P0 95.5 KiB (-23.0%, stricter); P1 143.7 KiB, -19.2% against four peers and +2.3% against five, so a miss by the stricter median. Idle: 61.3 KiB (+53.9%).
5. **On the same droplets, Amber core uses less CPU than every peer at P0; at P1, Go and Kemal use less.** Go: +2.0% at P1 with 16 connections, +13.9% at 256. Kemal: +4.5% and +16.9%. Amber core is 18-37% cheaper than both at P0 on the same droplets, so the gap is in P1's body path (JSON decode, schema validation, 16.6 KB allocated per request). The generated app ran in its own session only; there it used 5.3% to 19.5% more CPU per request than Amber core on the same droplets.
6. **Throughput follows from CPU on one vCPU.** The generated app carries 27,103/s at P0 with 16 connections (Kemal 27,548/s) and 20,308/s with 256 (the most of the six). At P1 it carries 12,223/s and 9,689/s; Go (14,629/s and 13,101/s) and Kemal (14,030/s and 11,347/s) carry more.
7. **Bytes on the wire.** The generated app's replies are 382 bytes at P0 and 520 at P1, measured at the target's network interface (TLS records and TCP/IP headers included): larger than Go (195, 333), Kemal (219, 357), Node (244, 382) and Phoenix (351, 489), smaller than Rails (600, 741). The 200 bytes over Amber core's 182 and 320 are the security headers the generated pipelines add. Requests are the same bytes for every framework (229 and 552).
8. **Behind Caddy, every row is dominated by Caddy; the generated app passes on CPU and misses on busy memory.** CPU 11.2-20.1% below the Caddy-row median at all four cells; busy memory 51.4% (P0) and 64.0% (P1) above it. Caddy itself spends 214-385 µs per request in the generated app's row. The Caddy row is how many people deploy; the PLAN 8 bar is each framework's own TLS server.
9. **Premium: AC6 measured no premium build; premium figures are future work.**

**Done-test** (PLAN section 7, AC6). The card stays open: two items wait on the defaults PRs and the re-measure, one on approval.

| Requirement | Status |
|---|---|
| A cross-framework table where each entry has its committed config, version and sha256 | Met. Section "Frameworks": each row's committed directory, versions, CPU target, toolchain sha256, lockfile sha256 and source commit, and the tarball sha256 each session ran. Full figures: `AC6/cross_framework_table.md`. |
| Each framework tuned per its own production guide (linked) | Met. Each `frameworks/<name>/README.md` lists every guide, what was applied, and the advice not applied with the reason. For Amber: the configuration guide and the performance guide; section "Frameworks" says what the generated app applies from each. |
| Amber's position against the median on CPU per request and memory per connection, at T1, C16 and C256 | Measured, for the generated row: CPU pass at all four cells; busy memory pass at P0 and miss at P1 (256 connections); idle memory miss. The 16-connection busy figures are reported and are not the bar (section "Caveats"). To be re-measured with the final defaults (re-measure). |
| The statement page and the Amber README section | Drafted (amberframework/amber#1511), waiting for the owner's approval; it states what the generated app meets and what it misses. |
| amber_cli generator changes so `amber new` meets the statement as generated, enforced by `check_generated_defaults.rb` | Pending amberframework/amber#1506 and amberframework/amber_cli#96 (#96 waits for an Amber beta containing #1506). The checker is on amber_release_benchmark `ac6-generated-defaults` at 9790068, a repository with no remote, so outsiders cannot yet run it. The generated app as measured misses two memory measures, so "meets the statement" holds only for what the statement claims: CPU per request. |
| Open-source and premium figures stated separately | Met: every figure here is open source; result 9 says what AC6 did for premium. |

## Sessions

| Session | Cells file | Harness commit | Rows | Runs kept | Droplet cost | Cleanup (`doctl` listing empty) |
|---|---|---|---|---:|---:|---|
| `ac6-202612040626` | `harness/cells/AC6-amber.json` | 8bc5857f | Amber core (own, Caddy) | 119/120 | $1.04 | yes |
| `ac6-202612040634` | `AC6-go-nethttp.json` | 8bc5857f | go-nethttp, Amber core own | 172/180 | $1.45 | yes |
| `ac6-202612040730` | `AC6-node-fastify.json` | a62de018 | node-fastify, Amber core own | 172/180 | $1.50 | yes |
| `ac6-202612040740` | `AC6-kemal.json` | c5a2a6f9 | kemal, Amber core own | 158/180 | $1.49 | yes |
| `ac6-202612040815` | `AC6-rails-puma.json` | fa1ef33a | rails-puma, Amber core own | 177/180 | $1.52 | yes |
| `ac6-202612040917` | `AC6-phoenix-bandit.json` | 4bcf3a56 | phoenix-bandit, Amber core own | 149/180 | $1.55 | yes |
| `ac6-202612040925` | `AC6-amber-generated.json` | dbec69cb | amber-generated, Amber core own | 171/180 | $1.57 | yes |

Total: 1,200 measured runs, 1,118 kept, 82 excluded (section "Exclusions"); $10.12 of droplet time. `AC6/doctl-final-check.txt` is the account-wide `doctl compute droplet list --tag-name amber-capacity` after the last session (empty).

Each session ran 3 droplet pairs, 5 runs of 60 s per cell after a 15 s warmup, and put one framework beside Amber core's own-front cells on the same droplets. Amber core's own-front row therefore pools 7 sessions and 21 pairs (95-102 runs per cell); every other row has 3 pairs and 15 runs per cell before exclusions. The smoke sessions `ac6-202612040607` and `ac6-202612040653` (1 pair, short runs) checked the pipeline and are not in any table.

Machines per pair: target `s-1vcpu-512mb-10gb` (1 vCPU, 512 MB, $4/month), load generator `c2-8vcpu-16gb` (8 dedicated vCPUs), one `s-4vcpu-8gb-amd` calibration droplet per session, Ubuntu 24.04 image 255376831, a private VPC. The load generator is a different size from AC1's and AC5's: see "Deviations".

## Frameworks

Every row runs the same workload: Round 27's 1,000 filler routes plus the measured endpoints, P0 (GET on a filler route, 200 `text/plain` "unused") and P1 (POST of the 257-byte schema JSON, decoded into a typed record, validated by `RequestContract`'s rules, 200 `application/json`, 422 on a bad body). `frameworks/smoke.rb` checked every row on every pair before its first run: P0 and P1 byte for byte against Amber's captured reference (`frameworks/reference/amber-reference.json`), every bad P1 answered 422, TLS 1.2 refused, TLS 1.3 negotiated with `TLS_AES_128_GCM_SHA256` and X25519 (`AC6/<session>/smoke/`). Request logging is off everywhere, production mode on.

**Identity.** A row's reproducible identity is its committed source (the framework directory at the session's harness commit; no framework file changed between the sessions except `node-fastify/framework.json`, which gained a target package pin at 10eba63e) together with its pinned toolchain and its lockfile, whose sha256 is given below. The tarball sha256 identifies the artifact each session built and ran; the tarballs are not built deterministically (archive timestamps differ), so a rebuild is not expected to match it. The pinned Caddy 2.11.9, for example, gave a different tarball sha256 in each session.

| Row | Committed config | Versions | CPU target of the build | Pinned toolchain (sha256) | Lockfile (sha256) | Tarball the session ran (sha256) | Process model |
|---|---|---|---|---|---|---|---|
| Amber, as generated | `frameworks/amber-generated/` (`framework.json`, `build.sh`, `run.sh`, `drop_in/`) | Amber 2.0.0-beta.17 at 6f49f147 (`bench/round28-ac6-defaults`), amber_cli c01ca63, crystal-alpha 1.22.3-incremental-8_2 (LLVM 21.1.8) | `--release --no-debug --mcpu=x86-64-v2` | crystal-alpha x86_64_linux bottle `5130ffa29d413538ea0017a54c062040027fa8e343ae0fa1a550f74dd9f5ac00` (source tarball `00ec184aa828f702071226ccf033725a88184dc57e0861adc524dc62ef5d35d3`), from tap `crimson-knight/homebrew-agent-crystal` at 258b7e67; amber_cli source `1399dba256af12d0ad031fd8660647fdf3226d6a97300312298c89ab6fd2c831` | `app/shard.lock` `9b1559e57664a6eacf13c7fc5bc1316fa59f07c0c393475a79bf50444ab35f25` | `2b336a303b081721124e40a20c70a069db9f90df61e1be63ff3118123441649b` | 1 Crystal process, at most 3,000 connections |
| Amber core (benchmark server, no pipes) | `benchmarks/schema_contract_http_server.cr`; `harness/cells/AC6-amber.json`; compiler pins `harness/tools.lock.json` (`compilers.D-new`) | crystal-alpha 1.22.3-incremental-8_2, Beryl 0.2.5 TLS through `amber/tls` | `--release --mcpu=x86-64-v2 -Dbenchmark_diagnostics -Dbenchmark_tls_beryl` | the same bottle `5130ffa29d…5ac00` and source `00ec184a…35d3` | Amber's own `shard.lock` at the session commit | binary `schema_contract_http_server-dnew` `da32711c1b67691a783f761f697270109ea27850878097cffc19fa6e6029531b`, byte-identical in all 9 sessions | 1 Crystal process |
| go-nethttp | `frameworks/go-nethttp/` (`main.go`) | Go 1.27.4, net/http and crypto/tls | `GOAMD64=v1` (Go's baseline x86-64) | `7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840` (go1.27.4.linux-amd64.tar.gz) | `go.mod` `22c988baa01cb9d76c8b295d20083ad7e36a8d20408717d27e9b9877f096cda4` (standard library only, no go.sum) | `b1324af2c52b5b5fd02775000fc62aa81a46fe004e9daca8129d74fcc770a26a` | 1 Go process, GOMAXPROCS default |
| node-fastify | `frameworks/node-fastify/` (`server.js`) | Node 26.14.0, Fastify 5.12.8 | the Node project's official prebuilt binary; V8 compiles JavaScript at run time | `a7fa9204c3f21869de0e3e6658ad8fbd119ade99de373d5791c3b72a7f34341c` (node-v26.14.0-linux-x64.tar.gz) | `package-lock.json` `f69dfe3eec58e489379740dc5a243694834fe8d0473eab2548a2dbb4dad2feca` | `2424a172808c57ed8cdfb3af579893796c2d7ecd8549ad6f88537dc65cc29290` | 1 Node process, `NODE_ENV=production`, logger off |
| rails-puma | `frameworks/rails-puma/` (`app/config/puma.rb`, `app/config/environments/production.rb`) | Ruby 4.0.9 with YJIT, Rails 8.1.4.1 (API), Puma 8.1.4 | Ruby built from source with `configure` defaults (gcc's generic x86-64); YJIT compiles at run time | `a8057adb39f51ad6dc3106237504c93dd792bb515837b4fe7817ae21ed7e51f4` (ruby-4.0.9.tar.xz) | `app/Gemfile.lock` `6b9b2851390bf369a78acec452b4aabe9c3fcbfea2e60a9dc472bb79dd598d8d` | `e21586aa35f2416ef49245c3620195bdfe1d516d023d4b69e929f15455c4590f` | 1 Puma process (single mode) x 3 threads, YJIT on, jemalloc |
| phoenix-bandit | `frameworks/phoenix-bandit/` (`app/config/`, `app/rel/vm.args.eex`) | Erlang/OTP 29.1.3, Elixir 1.20.5, Phoenix 1.8.17, Bandit 1.15.0 | OTP built from source with `configure` defaults; the BEAM JIT compiles at load time | `44d8ee7f0964537ddb328fe2f6307d3338c3fdd1b2826938d490907771ba70d2` (otp_src_29.1.3.tar.gz) | `app/mix.lock` `5ccfa77fa40d3ea6584a330612f08df5527e53634c6ce022c4c3abafab27425d` | `9872dfcc72f477bc69ee9318e1af1a46fc9dcb324934e1a8453a1f7195acafaf` | 1 BEAM process, 1 scheduler, busy-wait off, 100 acceptors |
| kemal | `frameworks/kemal/` (`src/`, `shard.yml`) | stock Crystal 1.22.3, Kemal 1.15.0, OpenSSL TLS (libssl3) | `--release --no-debug` (generic x86-64; no `--mcpu`) | `a4dafcc638cb4581c77d711180f1116a9f41b420c071b7fc61cdc35381546ab5` (crystal-1.22.3-1-linux-x86_64.tar.gz) | `shard.lock` `90e70b41933f8403a081bbbaeb8309e041991736f52efd9af96a2cf0e43e9f5d` | `a708b2dc778d68fd24280d01514444c6cc378fbefcfee521a1aa9072b76ed700` | 1 Crystal process, `KEMAL_ENV=production` |
| caddy (front for the Caddy row) | `frameworks/caddy/Caddyfile` | Caddy 2.11.9 (official release binary) | the official binary (Go's baseline x86-64) | `5b8cb7faf8726a2028ad96a66e54e6e81e8f361bc6175e5d22bbd997cc5177fb` (caddy_2.11.9_linux_amd64.tar.gz) | `Caddyfile` `b185fa6f235464c637b61f8cd8597b953852827ed37391e95db26ef075028873` | per session; `751f0e00e0fc171c18f71b28d780a143a061b0caf8c38c13fccb919480cd6485` in `ac6-202612040626` (the others are in each `session/session.json`) | 1 Caddy process, TLS 1.3, HTTP/1.1 to `127.0.0.1` with `X-Forwarded-Proto https` |

The CPU targets differ: both Amber rows target x86-64-v2, while Kemal and Go target the baseline x86-64. The same-droplet comparison with Kemal and Go (result 5) therefore compares binaries built for different CPU levels; the median verdicts have margins well beyond that difference. Every other pin (apt packages with archive sha256, Hex and gem checksums, shard archives) is in each `framework.json` under `pins`; a build fails closed on any mismatch. Each `build.json` (in `AC6/<session>/build/frameworks/<name>/`) records the tarball sha256 and the toolchain versions the build reported.

**Production guides applied.**
- Amber, as generated: [Amber V2 configuration guide](https://github.com/amberframework/amber/blob/6f49f14768f9cacfcda6b529979f91530da63386/docs/guides/configuration.md) and [Amber's performance guide](https://github.com/amberframework/amber/blob/6f49f14768f9cacfcda6b529979f91530da63386/docs/guides/performance.md) ("the fastest, smallest app from the start"), both at the Amber commit the row ran. From the configuration guide the generated app applies its environment file as `amber new --tls` writes it (production environment, no request logger, `server.ssl`, the connection limit, backlog and collector settings in section "Generated defaults"). From the performance guide's checklist it applies step 1 (built with crystal-alpha, so no PCRE2 or libyaml is linked), step 4 (TLS through `require "amber/tls"`, Beryl, no OpenSSL linked), step 5 (the 8 MiB starting heap, `server.gc_initial_heap_mib: 8`) and step 7 (the default release units); steps 2, 3 and 8 do not apply to a workload with no app regexes and no views, and steps 6 and 9 are macOS build and measuring steps. Also [crystal build](https://crystal-lang.org/reference/latest/man/crystal/index.html): `--release --no-debug`.
- Amber core: AC1's D-new configuration (`AC1/RESULTS.md`), the same build flags and TLS settings.
- go-nethttp: [net/http Server](https://pkg.go.dev/net/http#Server), [crypto/tls Config](https://pkg.go.dev/crypto/tls#Config), [Go GC guide](https://go.dev/doc/gc-guide), [Go security best practices](https://go.dev/doc/security/best-practices).
- node-fastify: [Fastify recommendations](https://fastify.dev/docs/latest/Guides/Recommendations/), [validation and serialization](https://fastify.dev/docs/latest/Reference/Validation-and-Serialization/), [Node in production](https://nodejs.org/en/learn/getting-started/nodejs-the-difference-between-development-and-production), [npm ci](https://docs.npmjs.com/cli/v11/commands/npm-ci), [node:tls](https://nodejs.org/api/tls.html).
- rails-puma: [Rails tuning for deployment](https://guides.rubyonrails.org/tuning_performance_for_deployment.html), [Rails 8.1.4.1 generated Dockerfile](https://github.com/rails/rails/blob/v8.1.4.1/railties/lib/rails/generators/rails/app/templates/Dockerfile.tt), [Puma deployment](https://github.com/puma/puma/blob/v8.1.4/docs/deployment/README.md), [Puma ssl_bind](https://github.com/puma/puma/blob/v8.1.4/README.md#binding-tcp--sockets), [YJIT](https://docs.ruby-lang.org/en/4.0/yjit/yjit_md.html).
- phoenix-bandit: [Phoenix deployment](https://hexdocs.pm/phoenix/1.8.17/deployment.html), [Phoenix releases](https://hexdocs.pm/phoenix/1.8.17/releases.html), [Bandit](https://hexdocs.pm/bandit/1.15.0/Bandit.html), [erl flags](https://www.erlang.org/doc/apps/erts/erl_cmd.html).
- kemal: [Kemal guide](https://kemalcr.com/guide/), [Crystal performance](https://crystal-lang.org/reference/latest/guides/performance.html), [crystal build](https://crystal-lang.org/reference/latest/man/crystal/index.html).
- caddy: [Keep Caddy running](https://caddyserver.com/docs/running), [reverse_proxy](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy), [tls](https://caddyserver.com/docs/caddyfile/directives/tls), [global options](https://caddyserver.com/docs/caddyfile/options).

## Amber against the median of the five peers (the PLAN 8 bar)

Own TLS server, TLS 1.3, 1,002 routes. Each measure has two peer medians:
- **without Phoenix at 256 connections**, because every Phoenix run there was excluded for oha client timeouts (four peers);
- **with Phoenix counted by those runs** (five peers).

The verdict takes the stricter of the two percentages. Client timeouts are excluded under the harness's client-error rule, which PLAN 4 does not list (section "Deviations"); their cause is not investigated, and F5 follows it up.

| Row | Measure | Cell | Amber | Median, four peers | Against it | Median with Phoenix's timeout runs | Against it | Verdict |
|---|---|---|---:|---:|---:|---:|---:|---|
| **Amber, as generated** (re-measure) | CPU per request | P0, 16 | 34.2 µs | 78.0 µs (5 peers) | -56.2% | same | same | pass |
| | CPU per request | P0, 256 | 44.9 µs | 72.5 µs | -38.1% | 94.2 µs | -52.3% | pass |
| | CPU per request | P1, 16 | 73.4 µs | 149.7 µs (5 peers) | -51.0% | same | same | pass |
| | CPU per request | P1, 256 | 91.7 µs | 121.0 µs | -24.2% | 162.5 µs | -43.6% | pass |
| | Memory per busy connection | P0, 256 | 110.8 KiB | 124.0 KiB | -10.7% | 139.4 KiB | -20.5% | pass |
| | Memory per busy connection | P1, 256 | 181.6 KiB | 177.8 KiB | +2.1% | 140.5 KiB | +29.2% | **miss** |
| | Memory per idle connection | 1,000 held | 58.1 KiB | 39.9 KiB (5 peers) | +45.7% | same | same | **miss** |
| Amber core (benchmark server, no pipes) | CPU per request | P0, 16 | 28.2 µs | 78.0 µs (5 peers) | -63.9% | same | same | pass |
| | CPU per request | P0, 256 | 38.0 µs | 72.5 µs | -47.6% | 94.2 µs | -59.7% | pass |
| | CPU per request | P1, 16 | 69.0 µs | 149.7 µs (5 peers) | -53.9% | same | same | pass |
| | CPU per request | P1, 256 | 85.2 µs | 121.0 µs | -29.6% | 162.5 µs | -47.6% | pass |
| | Memory per busy connection | P0, 256 | 95.5 KiB | 124.0 KiB | -23.0% | 139.4 KiB | -31.5% | pass |
| | Memory per busy connection | P1, 256 | 143.7 KiB | 177.8 KiB | -19.2% | 140.5 KiB | +2.3% | **miss** |
| | Memory per idle connection | 1,000 held | 61.3 KiB | 39.9 KiB (5 peers) | +53.9% | same | same | **miss** |

Phoenix counted by its timed-out runs: 251.2 and 383.8 µs per request, and 139.4 and 111.6 KiB per busy connection, at P0 and P1 with 256 connections.

### Own TLS server, every framework

| Framework | P0 C16 µs | P0 C256 µs | P1 C16 µs | P1 C256 µs | P0 req/s C16 / C256 | P1 req/s C16 / C256 | Busy KiB/conn P0 / P1 (256) | Idle KiB/conn (1,000) | Wire out B/reply P0 / P1 (16) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **Amber, as generated** (re-measure) | 34.2 | 44.9 | 73.4 | 91.7 | 27,103 / 20,308 | 12,223 / 9,689 | 110.8 / 181.6 | 58.1 | 382 / 520 |
| Amber core (benchmark server, no pipes) | 28.2 | 38.0 | 69.0 | 85.2 | 33,659 / 24,100 | 13,785 / 10,601 | 95.5 / 143.7 | 61.3 | 182 / 320 |
| go-nethttp | 44.5 | 50.8 | 66.3 | 74.7 | 21,577 / 19,233 | 14,629 / 13,101 | 60.0 / 60.0 | 31.4 | 195 / 333 |
| kemal | 34.1 | 48.0 | 67.2 | 79.6 | 27,548 / 18,902 | 14,030 / 11,347 | 174.5 / 215.2 | 84.0 | 219 / 357 |
| node-fastify | 78.0 | 94.2 | 149.7 | 162.5 | 11,135 / 9,355 | 5,774 / 5,383 | 73.5 / 140.5 | 28.1 | 244 / 382 |
| phoenix-bandit | 183.1 | n/a | 291.1 | n/a | 4,784 / n/a | 2,997 / n/a | n/a | 82.4 | 351 / 489 |
| rails-puma | 764.3 | 770.1 | 977.8 | 1,049.5 | 1,169 / 1,148 | 918 / 842 | 247.9 / 274.3 | 39.9 | 600 / 741 |

Ranges, p50 and p99 latency, peak memory, bytes in, and allocation per request for every cell are in `AC6/cross_framework_table.md`. Amber core's GC heap allocation per request is 1,522 B at P0 and 16,581 B at P1 (16 connections), as in AC1; it is measured only for the Crystal workload server.

### Same droplets: Amber core against each peer in that peer's session (CPU µs per request)

Same-droplet pairs remove host variance, which on this droplet size reaches about 1.5 times between pairs (AC1). Amber core ran beside every peer; the generated app ran in its own session only, where it is the peer.

| Peer (session) | P0 C16 | P0 C256 | P1 C16 | P1 C256 |
|---|---|---|---|---|
| go-nethttp (`ac6-202612040634`) | 28.2 vs 44.5 (-36.7%) | 38.1 vs 50.8 (-25.1%) | 67.6 vs 66.3 (**+2.0%**) | 85.1 vs 74.7 (**+13.9%**) |
| kemal (`ac6-202612040740`) | 27.8 vs 34.1 (-18.4%) | 38.5 vs 48.0 (-19.8%) | 70.2 vs 67.2 (**+4.5%**) | 93.0 vs 79.6 (**+16.9%**) |
| node-fastify (`ac6-202612040730`) | 32.0 vs 78.0 (-59.0%) | 39.0 vs 94.2 (-58.6%) | 78.0 vs 149.7 (-47.9%) | 92.0 vs 162.5 (-43.4%) |
| phoenix-bandit (`ac6-202612040917`) | 27.1 vs 183.1 (-85.2%) | 37.0 vs n/a | 65.1 vs 291.1 (-77.7%) | 81.1 vs n/a |
| rails-puma (`ac6-202612040815`) | 28.1 vs 764.3 (-96.3%) | 38.6 vs 770.1 (-95.0%) | 68.7 vs 977.8 (-93.0%) | 86.8 vs 1,049.5 (-91.7%) |
| Amber, as generated (`ac6-202612040925`) | 29.0 vs 34.2 (-15.2%) | 37.6 vs 44.9 (-16.3%) | 66.6 vs 73.4 (-9.3%) | 87.1 vs 91.7 (-5.0%) |

Go and Kemal edge Amber core at P1 on the same droplets. Kemal is a fair probe of where: it is Crystal too, serves TLS through OpenSSL (which cost Amber 5-21% more CPU than Beryl in AC1), and still uses less CPU than Amber core at P1 while using more at P0. Kemal's build targets the baseline x86-64 and Amber's x86-64-v2, which if anything favors Amber. The difference therefore sits in what Amber does with a request body: the schema decode and validation path, which allocates 16.6 KB per request against 1.5 KB at P0, with the collector at 25-33% of profile samples in the P1 profiles (`AC6/ac6-202612040626/T1-amber-own-P1-C256-R1002/pair*-profile/perf.svg`). Follow-up F2.

### Behind Caddy

Caddy terminates TLS 1.3 and proxies HTTP/1.1 to the framework on loopback; CPU and memory include Caddy's process. Every peer has kept runs here, so there is one median of five.

| Row | Measure | Cell | Amber | Peer median | Against it | Caddy's own share of Amber's figure |
|---|---|---|---:|---:|---:|---:|
| **Amber, as generated** | CPU per request | P0, 16 | 255.7 µs | 320.1 µs | -20.1% | 213.9 µs |
| | CPU per request | P0, 256 | 457.2 µs | 524.9 µs | -12.9% | 337.4 µs |
| | CPU per request | P1, 16 | 377.1 µs | 451.0 µs | -16.4% | 270.2 µs |
| | CPU per request | P1, 256 | 571.4 µs | 643.6 µs | -11.2% | 384.5 µs |
| | Memory per busy connection | P0, 256 | 379.2 KiB | 250.5 KiB | **+51.4%** | |
| | Memory per busy connection | P1, 256 | 422.7 KiB | 257.7 KiB | **+64.0%** | |
| Amber core | CPU per request | P0 / P1, 16 and 256 | 203.3 / 387.0 / 324.9 / 504.7 µs | 320.1 / 524.9 / 451.0 / 643.6 µs | -21.6% to -36.5% | 174.4-346.5 µs |
| | Memory per busy connection | P0 / P1, 256 | 332.0 / 371.0 KiB | 250.5 / 257.7 KiB | **+32.6% / +43.9%** | |

Behind Caddy at 256 connections, Amber core's own process spends 85.7 µs per request at P0 (38.0 µs on its own TLS server) and allocates 47,440 B per request (1,538 B on its own server). That pattern fits Caddy opening new upstream connections instead of reusing them: Caddy's `reverse_proxy` keeps a limited pool of idle upstream connections per host by default, fewer than 256, and this run left the pool at its defaults (`frameworks/caddy/README.md`). Not proven here; follow-up F4.

## Generated defaults (pending the defaults PRs)

Status: pending amberframework/amber#1506 and amberframework/amber_cli#96; #96 waits for an Amber beta that contains #1506. The design after review: Amber's framework defaults keep `server.max_connections` at 0 (no limit) and gain the settings below as typed `server.*` keys; the app `amber new` generates writes the tuned values into its environment files, so the tuning lives in the generated app, where a developer sees and sizes it. `check_generated_defaults.rb` fails a generated app that lacks them.

The measured `amber-generated` row was built from amber_cli c01ca63 on Amber 6f49f147, before review. It ran with a 3,000-connection limit, the same value generated apps write under the new design, and without the keep-alive idle and request-head read timeouts, which review added afterward. Those timeouts do not touch the throughput cells (every connection is busy); in the idle cell they would close connections held longer than 60 s, so that cell measures what an idle connection costs while it is open. The re-measure session after #1506 merges builds the generated row with the final defaults.

Evidence for the measured build: vault `reports/amber-capacity-2026-12-03/AC6/defaults/` (full amber suite on the defaults branch: 3,394 examples, 0 failures; amber_cli `spec/commands` and `spec/generators`: 342, 0 failures; the checker exits 0 on apps generated at c01ca63 for web, `--tls` and game, and exits 1 on apps generated at amber_cli main 671e2c5, naming each missing default).

| Default | Value | Where it lives | Number behind it |
|---|---|---|---|
| Connection limit | 3,000 per process in generated apps; Amber's framework default stays 0 (no limit) | Amber `server.max_connections`; `amber new` writes 3,000 into every environment file | AC1: an idle TLS connection on Beryl costs about 61 KiB (37 KiB plain); a 512 MB droplet has room for about 3,900-4,300; AC1's server was OOM-killed minutes after holding 4,500 |
| Open file limit | raised to the connection limit + 256 at start, when a limit is set | Amber `Amber::Server::RaiseOpenFileLimit` | systemd's soft limit of 1,024 would stop accepts near 1,000 connections |
| Keep-alive idle timeout | 60 s in generated apps | `amber new` writes it (#96, on the setting #1506 adds) | an idle keep-alive connection holds about 58-61 KiB (AC1, and this card) until it is closed |
| Request-head read timeout | set in generated apps (value in #96) | `amber new` writes it (#96, on the setting #1506 adds) | a client that opens a connection and sends its request head slowly holds a connection slot and its memory |
| Listen backlog | 4,096 | Amber `server.listen_backlog`; amber_cli writes it | AC1: both listeners ran Crystal's 128, below PLAN 11a's 4,096 |
| TLS version | 1.3 only | Beryl through `require "amber/tls"`; `amber new --tls` adds the require | PLAN section 3 |
| Cipher preference | `TLS_AES_128_GCM_SHA256` first | Amber `server.ssl.cipher_suites`; `amber new --tls` writes it | AC1's tuned TLS settings |
| Key exchange preference | X25519 first | Amber `server.ssl.key_exchange_groups`; `amber new --tls` writes it | AC1 |
| Session tickets | 1 per full handshake | Amber `server.ssl.session_ticket_count`; `amber new --tls` writes it | AC1 (OpenSSL had sent two until AC1's first review) |
| TCP_NODELAY | on | Amber `server.tcp_nodelay` (existing) | AC1 |
| ALPN | `http/1.1` in the measured build | Amber `Amber::TLS::LIST_OF_ALPN_PROTOCOLS` | AC1. Amber `v2-dev` now offers `h2` and `http/1.1` (the HTTP/2 server); oha spoke HTTP/1.1 in every run, so no figure here depends on it |
| Collector pace, web app | divisor 0 (the collector's own, 3) | Amber `server.gc_free_space_divisor`; amber_cli writes 0 | AC5: divisor 1 costs 12-25 MiB, about 200-400 idle TLS connections on 512 MB, and was measured on a relay, not HTTP |
| Collector pace, game relay | `GC_FREE_SPACE_DIVISOR=1` | amber_cli `deploy/<game>-relay.service` | AC5: 60% fewer collections, p99 delivery 19-61% lower, for 12-25 MiB more |
| Relay open files | `LimitNOFILE=65536` | the same unit | one descriptor per player socket |
| Starting collector heap | 8 MiB | Amber `server.gc_initial_heap_mib`; amber_cli writes it (unchanged by AC6) | the performance guide, step 5 |

**What the generated app costs against Amber core.** On the same droplets (`ac6-202612040925`) the generated app uses 17.9% more CPU per request at P0 with 16 connections, 19.5% at P0 with 256, 10.2% at P1 with 16 and 5.3% at P1 with 256 (Amber core 15.2%, 16.3%, 9.3% and 5.0% less). What the generated app adds on this path:
- the generated `lean_read` and `api` pipelines, each plugging `Amber::Pipe::Error` and `Amber::Pipe::SecurityHeaders`;
- the security headers themselves: 200 more bytes per reply on the wire (382 against 182 B at P0, 520 against 320 at P1), built, encrypted and sent on every request;
- the generated controller and routing path in place of the benchmark server's direct handlers.

The profiles do not single out one of these. The generated app's P1 profiles (`AC6/ac6-202612040925/T1-amber-generated-own-P1-C256-R1002/pair*-profile/perf.folded`) and Amber core's (`AC6/ac6-202612040626/...`) show the same leaf functions in about the same shares (collector marking and allocation, Beryl's AES-GCM, socket reads and writes, the schema validator), and the generated app's stacks unwind about 9 frames deep against 15 for Amber core, too shallow to attribute samples to the pipes. A per-pipe cost needs an experiment, not a profile: follow-up F3.

The generated app holds more memory at rest (28.0 MiB peak at P0 with 16 connections, against 13.5 MiB for Amber core); its 8 MiB starting heap accounts for part of that.

### Re-measure with the final defaults (after amber#1506 merges)

A session with `harness/cells/AC6-amber-generated.json`, the generated row rebuilt from the amber_cli release that follows #96 on the Amber beta containing #1506. Its numbers replace the generated row's numbers above; until then these cells hold placeholders.

| Measure | Cell | Generated app (re-measure) | Peer median (stricter) | Against it | Verdict |
|---|---|---:|---:|---:|---|
| CPU per request | P0, 16 | re-measure | 78.0 µs | re-measure | re-measure |
| CPU per request | P0, 256 | re-measure | 72.5 µs | re-measure | re-measure |
| CPU per request | P1, 16 | re-measure | 149.7 µs | re-measure | re-measure |
| CPU per request | P1, 256 | re-measure | 121.0 µs | re-measure | re-measure |
| Memory per busy connection | P0, 256 | re-measure | 124.0 KiB | re-measure | re-measure |
| Memory per busy connection | P1, 256 | re-measure | 140.5 KiB | re-measure | re-measure |
| Memory per idle connection | 1,000 held | re-measure | 39.9 KiB | re-measure | re-measure |

## Exclusions

`harness/analyze.rb` excludes a run only for a recorded reason, stored as a code with its detail (`exclusions` in each run record) and a sentence (`exclusion_reasons`); each is in its session's `summary.json`, and `combined.json` lists them per cell.

| Reason | Runs | Where |
|---|---:|---|
| Target CPU steal above 10% for more than 5 s | 46 | Amber core reference 26 (spread over all 7 sessions), kemal own 9, amber-generated own 5, kemal behind Caddy 3, go-nethttp own 2, node-fastify own 1 (that run also had 14 client timeouts) |
| Client timeouts only (client-error rule) | 35 | phoenix-bandit own at 256 connections: all 30 runs (P0 and P1); node-fastify own P1 at 256: 5 of 15 |
| Non-2xx reply | 1 | amber-generated behind Caddy, P0 at 256, `ac6-202612040925` pair 3 run 2: 31 of 67,880 replies were 502 from Caddy |

- **Phoenix at 256 connections on its own TLS server.** Every run timed out on some requests, so every run is excluded and the row reads n/a. P0: 15 runs, 102-513 timeouts each, 3,707 in all. P1: 15 runs, 1,080-1,452 each, 19,164 in all. Counting those runs anyway gives 3,475 req/s and 251.2 µs per request at P0, 2,301 req/s and 383.8 µs at P1 (`with_timeout_runs` in `combined.json`). The bar table reports every verdict both ways. The cause is not investigated (F5). Phoenix behind Caddy at 256 connections had no timeouts.
- **Node at 256 connections, P1.** 5 of 15 runs had 5-41 client timeouts (107 in all) and are excluded; the row stands on the other 10. With them, 5,325 req/s and 164.5 µs per request against 5,383 req/s and 162.5 µs without.
- **Phoenix behind Caddy, killed twice by the kernel for running out of memory.** On pairs 1 and 3 of `ac6-202612040917`, the BEAM process (about 100 MB anonymous plus 57 MB shared memory) was OOM-killed during the new-connection and handshake runs that follow a measured P0 run at 256 connections (10:29:59 and 10:44:29 UTC). The measured 60-second runs had completed with every reply 200. The harness recorded each death with its journal and the kernel's OOM lines (`AC6/ac6-202612040917/server_deaths-pair1.jsonl`, `-pair3.jsonl`) and started the server again before the next cell; no measured run is affected.
- **The 502 run.** No server death was recorded in that session, and the target's journal for that run was not kept, so the cause of the 31 replies is unknown. The other 14 runs of that cell had none.
- **Steal.** The Amber core reference cells ran in every session, so they met every busy host; their 26 exclusions are spread over all seven sessions, at most 10 in one session (`ac6-202612040740`, whose pair 1 had steal bursts of up to 57 s).
- **No run was excluded for the load generator.** Its highest one-second CPU reading in any kept run was 28.7% (`ac6-202612040925`, `T1-amber-own-P0-C16`, pair1-run5), against the 70% line.
- **Earlier attempts** are kept under `attempts/`: `AC6-sizes-unavailable-202612040544` (the planned load-generator size could not be created), `AC6-smoke-amber-only-202612040546` (harness check: smoke 17/17, idle 1,000 at 62 KB per connection, as AC1), `AC6-smoke-stale-helpers-202612040600` (framework helpers not yet committed). The smoke sessions `ac6-202612040607` and `ac6-202612040653` are under `AC6/`; their 54 packet samples are empty (header only), as `AC6/pcap_manifest.sha256` shows; every measured session's samples hold packets.

## Deviations from the plan

- **Client errors as an exclusion reason.** PLAN 4 lists steal, non-2xx replies and load-generator CPU. The harness also excludes runs with oha client errors; in AC6 every such run had timeouts only. It changes one verdict basis (Phoenix at 256 connections), which is why the bar table gives both medians and takes the stricter.
- **Calibration under 3x on 12 of 21 pairs.** PLAN 11a.3c asks that the load generator reach at least three times the target's highest requests per second against a 4-vCPU static responder. Per pair, the responder's best over the highest kept target run is 2.44-2.98 on 12 pairs and 3.11-3.61 on the other 9 (`cross_framework_table.md`, "Load-generator calibration"; `calibration` in each `summary.json`). The responders topped out at 90,433-112,346/s while the load generator, with 8 dedicated vCPUs, used at most 28.7% of its CPU in any second of any kept run, so the responder, not the generator, limited the calibration. No run is excluded for it.
- **Load-generator CPU rule.** The exclusion line is the run's mean load-generator CPU above 70%; PLAN 11a.3d says it stays under 70%. The highest one-second reading in any kept run, 28.7%, is under the line either way.
- **Load generator size.** `c2-8vcpu-16gb`, not the Premium Intel size AC1 and AC5 used: on 2026-12-04 those sizes could not be created in nyc1 (`attempts/AC6-sizes-unavailable-202612040544`). It has 8 dedicated vCPUs, which PLAN 11a.1 prefers. Amber core's own-front figures match AC1's T1/D-new cells within host variance (P0 at 16 connections: 28.2 against 29.3 µs; idle: 61.3 against 60.8 KiB).

## Caveats

- **Busy memory per connection is the bar at 256 connections.** It is the median peak process-tree Pss during the runs, minus the median Pss of the same server freshly started and at rest, divided by the connections. At 16 connections the same method divides the collector's heap growth by 16, so it measures heap swings more than connections (one peer's figure comes out negative: Phoenix, -219.6 KiB at P0). The 16-connection results, which are not the bar: Amber, as generated, 670.8 KiB at P0 against a 347.1 KiB median (+93.3%) and 2,473.3 KiB at P1 against 1,430.4 KiB (+72.9%); Amber core 288.8 KiB (-16.8%) and 1,379.6 KiB (-3.6%). The figure also depends on run order: a variant's process serves its cells in a rotating order, so a 256-connection peak includes whatever earlier runs left in the heap. It includes each in-flight request's working set, not only connection state; the idle cells measure connection state alone.
- **Idle memory per connection** is (process-tree Pss at 1,000 held TLS connections, each after a handshake and one GET, minus Pss at 0) / 1,000, median of 3 pairs. Every server kept all 1,000 connections open (`established_on_target` 1,000 on every pair). The whole-machine figure (drop in MemAvailable) is also in `combined.json`; AC1 showed that its starting reading is taken before memory settles after the warmup, so this report compares process figures only.
- **Process tree.** CPU per request is the cgroup `usage_usec` of every process in the server's systemd units (Caddy's unit included in the Caddy row), so worker processes, helper processes and runtime threads all count. Memory is Pss summed over the same processes. In every measured run, `cpu.json` names the expected processes.
- **Pooled Amber core against three-pair peers.** Amber core's own-front row pools 21 pairs; each peer has 3. The same-droplet table is the comparison free of that difference.
- **One TLS library per framework.** Amber serves TLS through Beryl; Go through crypto/tls; Node, Rails and Kemal through OpenSSL; Phoenix through Erlang's `ssl`. Each is its framework's production TLS path, which is what the bar compares.
- **Phoenix offers HTTP/2 through ALPN; the measured Amber builds, Go, Kemal and Caddy offer `http/1.1`.** oha speaks HTTP/1.1 to every server, so every measured run is HTTP/1.1.

## Predictions against results

| Prediction | Outcome |
|---|---|
| PLAN 8 and section 1: Amber beats the median of the five peers on CPU per request and memory per connection at T1, at 16 and 256 connections | For the app `amber new --tls` generates: CPU holds at all four cells (24-56% below). Busy memory at 256 holds at P0 (11% below) and fails at P1 (2% above four peers, 29% above five). Idle memory fails (46% above). |
| H2 (PLAN 9): about 8 KiB per TLS connection once Beryl serves TLS | Fails, as AC1 found: Beryl adds about 24 KiB to a 37 KiB plain connection; 58.1 KiB (generated) and 61.3 KiB (core) in all here. |
| The generated app meets the statement as generated (PLAN 7 AC6, PLAN 12 lesson #20261107174251) | Holds for CPU only; the statement claims CPU and states each memory measure as a pass or a miss. To be re-measured with the final defaults. |
| H6 (PLAN 9): one $4 droplet carries a few thousand co-op players | Refuted in AC5 (floor 200, median 300, best 600 players); carried into the statement unchanged. |

## Follow-ups

- **F1, idle connection memory (proposed card AC9).** Bring Amber's idle TLS connection from 58-61 KiB to the peer median (39.9 KiB) or below, measured by the idle cell (1,000 held). AC1's split points at two places: Beryl's 24 KiB per connection (its record buffers are AC1's first suspect) and the 37 KiB plain-HTTP connection (the connection fiber's stack and the HTTP server's IO buffers are where to look first). Node holds an idle TLS connection in 28.1 KiB and Go in 31.4 KiB, so the bar is reachable. Done-test: the generated app's idle cell at or below the peer median on three pairs, with the 256-connection CPU and busy-memory cells no worse.
- **F2, the P1 body path and busy memory at P1.** Reduce what Amber spends between the parsed request and the reply at P1 (schema decode and validation, 16.6 KB allocated per request), against Kemal and Go on the same droplets, and with it the P1 busy-memory miss. Done-test: Amber core at or below Go and Kemal on the same-droplet P1 cells, and the generated app's P1 busy memory below the stricter median.
- **F3, the generated app's 5-20% CPU over Amber core.** Measure each generated pipe's cost by removing one at a time in a generated app (SecurityHeaders, Error), and decide which security headers a JSON API reply needs (the 200 bytes per reply).
- **F4, the Caddy row's upstream connections.** Rerun the Caddy row with Caddy's upstream keep-alive pool sized for 256 connections and compare Amber's allocation per request and busy memory behind Caddy.
- **F5, Phoenix at 256 connections on its own TLS server.** Find why oha times out against Bandit's TLS listener at 256 connections (no timeouts behind Caddy) and whether a production setting the guides name removes it; then the bar needs one median.
- **F6, premium figures.** AC6 measured no premium build; a premium row on these cells is future work.
- **F7, the re-measure.** After amber#1506 merges, run `AC6-amber-generated.json` with the final defaults and replace the generated row's figures and the placeholders.

## Reproduce one cell

From the amber repository, with `doctl` signed in to a DigitalOcean account. For an exact rerun of a session, check out the harness commit it ran first (table "Sessions"): sessions `ac6-202612040626` and `ac6-202612040634` ran 8bc5857f, which predates 00dbdf2b (a stale profiling unit could hold the port; it touched no measured run) and a62de018 (servers that die between runs are recorded and restarted). At this branch's head the harness has both fixes.

```sh
git checkout <harness commit>             # e.g. dbec69cb for ac6-202612040925; or stay at the head for the current harness
cd benchmarks/digitalocean/round28/harness
/usr/bin/ruby round28.rb preflight
/usr/bin/ruby round28.rb session cells/AC6-amber-generated.json   # the generated app beside Amber core, 3 pairs, about 1.2 hours, about $1.60
/usr/bin/ruby round28.rb session cells/AC6-go-nethttp.json --alongside <id of a session still running>
/usr/bin/ruby analyze.rb ../AC6/<session id>
/usr/bin/ruby analyze_ac6.rb                                       # rewrites ../AC6/combined.json and ../AC6/cross_framework_table.md from every session under ../AC6
```

`round28.rb` refuses to start while droplets tagged `amber-capacity` or a harness VPC exist; `--alongside SESSION[,SESSION]` names sessions still running whose droplets it may share the account with, which is how up to three sessions ran at once. To rerun one cell only, copy a cells file, keep the one entry in `"cells"` you want (for example `{"framework": "amber-generated", "front": "own", "transport": "T1", "routes": "R1002", "kind": "throughput", "payload": "P1", "connections": 256}`), set `"pairs"` to 1, and commit it: the harness refuses to start with uncommitted changes to itself, the frameworks or the workload source, so that every run names a commit. The session creates its droplets, builds every binary and framework from pinned, hash-checked sources, runs, and destroys its droplets in an `ensure` step; `round28.rb cleanup` destroys anything tagged `amber-capacity` by hand. A rerun should land inside the reported range for that cell; host variance between pairs reaches about 1.5 times on this droplet size.

## Paper trail

| Item | Where |
|---|---|
| Environment for every run | `AC6/<session>/<cell>/<run>/environment.json`; `AC6/<session>/session/session.json` (lock, droplets, prices, timeline, framework builds) |
| Raw tool output | each run folder: `load.json`, `cpu.json`, `tree.tsv`, `smaps.tsv`, `proc_stat.tsv`, `loadgen_proc_stat.tsv`, `sockstat.tsv`, `slab.txt`, `wire.json`, `per_connection.json`, `alloc.json` and `gc.tsv` (Amber core rows), `handshake/`, `full_handshake/`; idle cells: `idle.json`; profiles: `pair*-profile/perf.svg` and `perf.folded`; calibration: `pairs/pair<k>/calibration/` |
| Scripts | `harness/round28.rb`, `harness/remote/`, `harness/analyze.rb`, `harness/analyze_ac6.rb`, `harness/cells/make_ac6_cells.rb`, `harness/cells/AC6-*.json`; each session's commit in the "Sessions" table. The committed `summary.json` files, `combined.json` and `cross_framework_table.md` were rewritten by `analyze.rb` and `analyze_ac6.rb` at this branch's head (structured exclusion codes, calibration ratios, paths relative to `round28/`); no figure changed. |
| Frameworks | `frameworks/<name>/` and `frameworks/smoke.rb`; smoke output per pair in `AC6/<session>/smoke/` |
| Droplet creation and destruction | `session/session.json` `timeline`; `AC6/<session>/cleanup/doctl-after.txt`; `AC6/doctl-final-check.txt` |
| Packet samples | gzipped in the evidence vault, `reports/amber-capacity-2026-12-03/AC6/pcaps/`; sha256 of each original in `AC6/pcap_manifest.sha256` |
| Generated defaults | pending amberframework/amber#1506 and amberframework/amber_cli#96; the measured row: Amber `bench/round28-ac6-defaults` (839f7747), amber_cli `ac6-generated-defaults` (c01ca63), amber_release_benchmark `ac6-generated-defaults` (9790068, local only); evidence in vault `reports/amber-capacity-2026-12-03/AC6/defaults/` |
| Review | vault `reports/amber-capacity-2026-12-03/AC6/reviews/review-1510-1.md` (round 1) |
