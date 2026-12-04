# Capacity on the smallest droplet

What one Amber process carries on DigitalOcean's smallest droplet (`s-1vcpu-512mb-10gb`: 1 vCPU, 512 MB, $4/month) with TLS 1.3 on, measured against Go, Node, Rails, Phoenix and Kemal on the same droplets, and how to rerun any of it yourself.

The numbers come from Round 28 of Amber's DigitalOcean benchmarks, cards AC1, AC5 and AC6, run on 2026-12-03 and 2026-12-04 in nyc1. Each card's `RESULTS.md` holds the method, every table, every excluded run with its reason, and the raw output of every run: `benchmarks/digitalocean/round28/AC1/`, `AC5/` and `AC6/`.

## The setup

- Target: `s-1vcpu-512mb-10gb`, Ubuntu 24.04. Load generator: `c2-8vcpu-16gb` on the same private network, driving the target with `oha`.
- TLS 1.3 only, served by each framework's own TLS server: for Amber, its Beryl listener (`require "amber/tls"`), with `TLS_AES_128_GCM_SHA256` and X25519. Keep-alive connections, HTTP/1.1.
- Amber built with crystal-alpha 1.22.3-incremental-8_2, `--release --mcpu=x86-64-v2`. The other frameworks are built and configured from their own production guides; each one's configuration, pinned versions and sha256 are in `benchmarks/digitalocean/round28/frameworks/<name>/`, with a README naming every guide and what was applied.
- The same route table everywhere (1,000 filler routes plus the measured ones) and the same two requests:
  - **P0**: a GET on a filler route, answered 200 `text/plain`;
  - **P1**: a 257-byte JSON POST, decoded into a typed record, validated (lengths, UUID, email, ranges, enum, no extra properties), answered 200 with a 136-byte JSON body.
- 3 droplet pairs per framework, 5 runs of 60 seconds per cell after a 15-second warmup. Figures are medians of the kept runs.

## What Amber carries

| Measure | Figure |
|---|---|
| Requests per second, P0 | 33,659/s with 16 connections (24,459-45,327 over 95 runs on 21 droplets); 24,100/s with 256 |
| Requests per second, P1 | 13,785/s with 16 connections (8,887-20,474); 10,601/s with 256 |
| Server CPU per request | 28.2 µs (P0, 16), 38.0 µs (P0, 256), 69.0 µs (P1, 16), 85.2 µs (P1, 256) |
| Memory per busy connection, 256 connections | 95.5 KiB (P0), 143.7 KiB (P1) |
| Memory per idle TLS connection, 1,000 held | 61.3 KiB |
| Idle TLS connections that fit in 512 MB, keeping 32 MiB free | about 3,900-4,300 (AC1); generated apps cap at 3,000 per process (`server.max_connections`) |
| Bytes on the wire per request, TLS and TCP/IP included | 229 in, 182 out (P0); 552 in, 320 out (P1) |
| Co-op game players, rooms of 4 over WebSockets on TLS 1.3, p99 delivery at or under 50 ms for 10 minutes with nothing lost | at least 200 on every droplet measured, 300 median, 600 on the quietest host (AC5) |

## Against the average

"Average" is the median of five peers on the same droplets: Go net/http, Node with Fastify, Rails with Puma and YJIT, Phoenix with Bandit, and Kemal. The bar is CPU per request and memory per connection, with each framework serving TLS itself.

| Measure | Amber | Median of the peers | Amber against the median |
|---|---:|---:|---:|
| CPU per request, P0, 16 connections | 28.2 µs | 78.0 µs | 63.9% less |
| CPU per request, P0, 256 connections | 38.0 µs | 72.5 µs | 47.6% less |
| CPU per request, P1, 16 connections | 69.0 µs | 149.7 µs | 53.9% less |
| CPU per request, P1, 256 connections | 85.2 µs | 121.0 µs | 29.6% less |
| Memory per busy connection, P0, 256 connections | 95.5 KiB | 124.0 KiB | 23.0% less |
| Memory per busy connection, P1, 256 connections | 143.7 KiB | 177.8 KiB | 19.2% less |
| Memory per idle connection, 1,000 held | 61.3 KiB | 39.9 KiB | **53.9% more** |

At 256 connections the median counts four peers: every Phoenix run at 256 connections on its own TLS server had client timeouts and was excluded. Counting those runs would raise the median, so leaving them out makes the comparison harder for Amber.

Where Amber is not ahead:
- **Idle connections cost more than average.** Node holds an idle TLS connection in 28.1 KiB, Go in 31.4, Rails in 39.9; Phoenix (82.4) and Kemal (84.0) use more than Amber. About 37 KiB of Amber's 61 KiB is the plain HTTP connection and about 24 KiB is the TLS state (AC1). This is the next thing to fix.
- **Validated JSON on the same droplets: Go and Kemal use less CPU.** Go by 2.0% at 16 connections and 13.9% at 256; Kemal by 4.5% and 16.9%. At P0 Amber uses less than both. The gap is in Amber's request-body path (schema decode and validation).
- **The app `amber new --tls` generates** uses 5.3% to 19.5% more CPU per request than the bare benchmark server, and stays below the peer median on CPU in every cell. Its busy-connection memory at P1 is 2.1% above the median (181.6 against 177.8 KiB), and its idle-connection memory 45.7% above (58.1 KiB).
- **Co-op games** reach hundreds of players per $4 droplet, not thousands; the delivery tail (garbage collection and the shared host) sets the limit before CPU or memory do (AC5).

Behind Caddy (Caddy terminating TLS and proxying to the framework on loopback), Amber still uses less CPU than the median, but more memory per busy connection (32.6% and 43.9% above). Both rows are in `benchmarks/digitalocean/round28/AC6/cross_framework_table.md`.

**Premium**: AC6 measured no premium build; premium figures are future work.

## What `amber new` sets for this droplet

Amber's own server defaults place no limit on connections (`server.max_connections: 0`); the tuning for this droplet lives in the app `amber new` generates, written into its `config/environments/*.yml` where you can see and resize it:

- at most 3,000 connections per process (`server.max_connections`; with a limit set, the server raises its open-file limit to fit), below the 3,900-4,300 idle TLS connections that fit in 512 MB;
- a listen backlog of 4,096 (`server.listen_backlog`), so a burst of new clients waits instead of being dropped;
- a 60-second keep-alive idle timeout, so an idle connection, and the 61 KiB it holds, is closed after a minute;
- a request-head read timeout, so a client that sends its request slowly cannot hold a connection open;
- with `--tls`: TLS 1.3 only, AES-128-GCM and X25519 first, and one session ticket per handshake (`server.ssl`).

These settings arrive with the Amber beta that contains amberframework/amber#1506 and the amber_cli release that follows amberframework/amber_cli#96. The generated app measured above was built before review added the two timeouts; they do not touch its throughput cells, where every connection is busy. The configuration guide documents each setting; `benchmarks/digitalocean/round28/AC6/RESULTS.md` gives the measurement behind each value.

## Rerun a cell yourself

You need a DigitalOcean account with `doctl` signed in, Ruby, and a checkout of this repository. From `benchmarks/digitalocean/round28/harness`:

```sh
/usr/bin/ruby round28.rb preflight
/usr/bin/ruby round28.rb session cells/AC6-go-nethttp.json   # Go beside Amber on 3 droplet pairs: about 1.2 hours, about $1.50
/usr/bin/ruby analyze.rb ../AC6/<session id>
/usr/bin/ruby analyze_ac6.rb                                 # rebuilds AC6/combined.json and AC6/cross_framework_table.md
```

Every other framework has its own cells file (`cells/AC6-<name>.json`). To run one cell only, copy a cells file, keep the one entry under `"cells"` you want, set `"pairs"` to 1, and commit it: the harness refuses to start with uncommitted changes, so every run names a commit. A session creates its own droplets, builds everything from pinned sources checked by sha256 (a mismatch stops the build), and destroys its droplets when it ends; `round28.rb cleanup` removes anything left behind. Expect a rerun to land inside the reported range; on this droplet size the same work can cost up to about 1.5 times more on a busy host than on a quiet one, which is why every cell runs on three pairs.
