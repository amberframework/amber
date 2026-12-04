# Capacity on the smallest droplet

What an app made by `amber new --tls` carries on DigitalOcean's smallest droplet (`s-1vcpu-512mb-10gb`: 1 vCPU, 512 MB, $4/month) with TLS 1.3 on, measured against Go, Node, Rails, Phoenix and Kemal on the same droplets, and how to rerun any of it yourself.

The numbers come from Round 28 of Amber's DigitalOcean benchmarks, cards AC1, AC5 and AC6, run on 2026-12-03 and 2026-12-04 in nyc1. Each card's `RESULTS.md` holds the method, every table, every excluded run with its reason, and the raw output of every run: `benchmarks/digitalocean/round28/AC1/`, `AC5/` and `AC6/`.

> **To be re-measured with the final defaults after amberframework/amber#1506 merges.** The generated app measured here was built before review changed the generated defaults (see "What `amber new` sets for this droplet"). A re-measure session follows once #1506 lands, and its numbers will replace the ones on this page.

## The setup

- Target: `s-1vcpu-512mb-10gb`, Ubuntu 24.04. Load generator: `c2-8vcpu-16gb` on the same private network, driving the target with `oha`.
- TLS 1.3 only, served by each framework's own TLS server: for Amber, its Beryl listener (`require "amber/tls"`, which `amber new --tls` writes), with `TLS_AES_128_GCM_SHA256` and X25519. Keep-alive connections, HTTP/1.1.
- Amber's row is the app `amber new --tls` generates, kept as generated (its pipelines, controllers, security headers and configuration), plus the two measured endpoints, built with crystal-alpha 1.22.3-incremental-8_2. The other frameworks are built and configured from their own production guides; each one's configuration, pinned versions and sha256 are in `benchmarks/digitalocean/round28/frameworks/<name>/`, with a README naming every guide and what was applied.
- The same route table everywhere (1,000 filler routes plus the measured ones) and the same two requests:
  - **P0**: a GET on a filler route, answered 200 `text/plain`;
  - **P1**: a 257-byte JSON POST, decoded into a typed record, validated (lengths, UUID, email, ranges, enum, no extra properties), answered 200 with a 136-byte JSON body.
- 3 droplet pairs per framework, 5 runs of 60 seconds per cell after a 15-second warmup. Figures are medians of the kept runs.

## What the generated app meets, and what it misses

"Average" is the median of five peers on the same droplets: Go net/http, Node with Fastify, Rails with Puma and YJIT, Phoenix with Bandit, and Kemal. The bar is CPU per request and memory per connection, with each framework serving TLS itself.

At 256 connections, every Phoenix run on its own TLS server had client timeouts, and the harness excludes runs with client errors. Each measure there is judged against two medians, four peers without Phoenix and five peers with Phoenix counted by those runs, and the verdict below takes the stricter. The timeouts' cause has not been investigated yet.

| Measure | Generated app | Peer median (stricter) | Against it | Verdict |
|---|---:|---:|---:|---|
| CPU per request, P0, 16 connections | 34.2 µs | 78.0 µs | 56.2% less | pass |
| CPU per request, P0, 256 connections | 44.9 µs | 72.5 µs | 38.1% less | pass |
| CPU per request, P1, 16 connections | 73.4 µs | 149.7 µs | 51.0% less | pass |
| CPU per request, P1, 256 connections | 91.7 µs | 121.0 µs | 24.2% less | pass |
| Memory per busy connection, P0, 256 connections | 110.8 KiB | 124.0 KiB | 10.7% less | pass |
| Memory per busy connection, P1, 256 connections | 181.6 KiB | 140.5 KiB | **29.2% more** | **miss** |
| Memory per idle TLS connection, 1,000 held | 58.1 KiB | 39.9 KiB | **45.7% more** | **miss** |

So the claim is CPU: an app as `amber new --tls` generates it spends less server CPU per request than the median of these five frameworks in every cell measured. Memory is not above average yet:
- **Busy connections at P1**: 2.1% above the four-peer median, 29.2% above the five-peer one.
- **Idle connections**: Node holds an idle TLS connection in 28.1 KiB, Go in 31.4, Rails in 39.9; Phoenix (82.4) and Kemal (84.0) use more than Amber. About 37 KiB of an Amber idle connection is the plain HTTP connection and about 24 KiB is the TLS state (AC1). This is the next thing to fix.

Behind Caddy (Caddy terminating TLS and proxying to the framework on loopback), the generated app still uses less CPU per request than the median (11.2% to 20.1% less) and more memory per busy connection (51.4% and 64.0% more). Every row is in `benchmarks/digitalocean/round28/AC6/cross_framework_table.md`.

**Premium**: AC6 measured no premium build; premium figures are future work.

## Other figures for the generated app

| Measure | Figure |
|---|---|
| Requests per second, P0 | 27,103/s with 16 connections; 20,308/s with 256 |
| Requests per second, P1 | 12,223/s with 16 connections; 9,689/s with 256 |
| Bytes on the wire per request, TLS and TCP/IP included | 229 in, 382 out (P0); 552 in, 520 out (P1). The replies carry about 200 bytes of security headers. |
| Idle TLS connections that fit in 512 MB, keeping 32 MiB free | about 3,900-4,300 (AC1); generated apps cap at 3,000 per process |
| Co-op game players, rooms of 4 over WebSockets on TLS 1.3, p99 delivery at or under 50 ms for 10 minutes with nothing lost | at least 200 on every droplet measured, 300 median, 600 on the quietest host (AC5, the game kit's relay) |

Amber's core alone (the benchmark server in `benchmarks/schema_contract_http_server.cr`: router and schema path, no pipes) uses 5% to 20% less CPU per request than the generated app on the same droplets; its figures are in the AC6 tables as a separate row, and they are not what an app runs.

## What `amber new` sets for this droplet

Amber's own server defaults place no limit on connections (`server.max_connections: 0`); the tuning for this droplet lives in the app `amber new` generates, written into its `config/environments/*.yml` where you can see and resize it:

- at most 3,000 connections per process (`server.max_connections`; with a limit set, the server raises its open-file limit to fit), below the 3,900-4,300 idle TLS connections that fit in 512 MB;
- a listen backlog of 4,096 (`server.listen_backlog`), so a burst of new clients waits instead of being dropped;
- a 60-second keep-alive idle timeout, so an idle connection, and the memory it holds, is closed after a minute;
- a request-head read timeout, so a client that sends its request slowly cannot hold a connection open;
- with `--tls`: TLS 1.3 only, AES-128-GCM and X25519 first, and one session ticket per handshake (`server.ssl`).

These settings arrive with the Amber beta that contains amberframework/amber#1506 and the amber_cli release that follows amberframework/amber_cli#96. The generated app measured above was built before review added the two timeouts and before the connection limit moved from Amber's defaults into the generated files; the re-measure builds it with the final defaults. The [configuration guide](configuration.md) documents each setting, and the [performance guide](performance.md) is the production checklist the generated app follows (crystal-alpha, TLS through `amber/tls`, the 8 MiB starting heap, the default release units); `benchmarks/digitalocean/round28/AC6/RESULTS.md` gives the measurement behind each value.

## Rerun a cell yourself

You need a DigitalOcean account with `doctl` signed in, Ruby, and a checkout of this repository. For an exact rerun, first check out the harness commit the session ran (each session's commit is in `AC6/RESULTS.md`, table "Sessions"). Then, from `benchmarks/digitalocean/round28/harness`:

```sh
/usr/bin/ruby round28.rb preflight
/usr/bin/ruby round28.rb session cells/AC6-amber-generated.json   # the generated app on 3 droplet pairs: about 1.2 hours, about $1.60
/usr/bin/ruby analyze.rb ../AC6/<session id>
/usr/bin/ruby analyze_ac6.rb                                       # rebuilds AC6/combined.json and AC6/cross_framework_table.md
```

Every other framework has its own cells file (`cells/AC6-<name>.json`); to run a second session while one is still running, add `--alongside <id of the running session>`. To run one cell only, copy a cells file, keep the one entry under `"cells"` you want, set `"pairs"` to 1, and commit it: the harness refuses to start with uncommitted changes, so every run names a commit. A session creates its own droplets, builds everything from pinned sources checked by sha256 (a mismatch stops the build), and destroys its droplets when it ends; `round28.rb cleanup` removes anything left behind. Expect a rerun to land inside the reported range; on this droplet size the same work can cost up to about 1.5 times more on a busy host than on a quiet one, which is why every cell runs on three pairs.
