# kemal: Kemal on stock Crystal (Round 28 AC6 peer)

Kemal 1.15.0 (its current release) on stock Crystal 1.22.3, the official linux-x86_64 tarball
that `harness/tools.lock.json` already pins (Amber's D-old compiler). TLS is the Crystal
standard library's OpenSSL server. It serves the AC6 workload from
[`benchmarks/schema_contract_http_server.cr`](../../../../schema_contract_http_server.cr):
1,000 filler routes `GET /bench/filler/N/:id`, plus `POST /bench/json-decode-only` and
`POST /bench/validated`.

| File | What it is |
|---|---|
| `src/kemal_server.cr` | the Kemal app: routes, the `RequestContract` and `Acknowledgement` `JSON::Serializable` structs, the TLS listener |
| `shard.yml`, `shard.lock` | Kemal pinned at 1.15.0; the lock resolves radix 0.4.1, exception_page 0.5.0, backtracer 1.2.4 |
| `build.sh OUT_DIR` | installs the pinned apt build packages (index SHA256 and `.deb` sha256 checked), stock Crystal under `/opt/r28/kemal/toolchain` (sha256 checked), and each locked shard from its GitHub archive at the locked commit (sha256 checked; versions and repositories checked against `shard.lock`); then `crystal build --release --no-debug` with `KEMAL_ENV=production`, and packs the binary with the shared libraries it links (OpenSSL, PCRE2, zlib) into `kemal.tar.gz`, plus `build.json` |
| `run.sh` | `exec`s the binary with `KEMAL_ENV=production` and `LD_LIBRARY_PATH` at the bundled libraries; reads `PORT`, `MODE` (`tls` or `plain`), `TLS_CERT`, `TLS_KEY`, `BIND` |
| `framework.json` | versions, pins, guides, process model (INTERFACE.md) |

Stock `shards install` checks no archive hashes, so the build fetches each locked shard itself
and checks its sha256; the result is the `lib/` that `shards install --frozen` would produce.

## The workload

- P0: `GET /bench/filler/0/1` replies 200, `Content-Type: text/plain`, body `unused`.
- P1: `POST /bench/validated` reads the body straight into `RequestContract`, a
  `JSON::Serializable` struct with `JSON::Serializable::Strict` (unknown properties raise) and
  non-nilable fields (missing fields raise), then `valid?` checks RequestContract's rules:
  `request_id` 20..40 characters, `account_id` parsed by `UUID.parse?` (the forms Amber's
  `UUID.new` accepts), `email` the same loose shape as `Amber::Support::TextFormats.loose_email?`,
  `quantity` 1..100, `priority` 1, 2 or 3, `note` at most 200 characters. Valid input gets 200
  with `Content-Type: application/json` and `Acknowledgement#to_json` in Amber's field order;
  invalid input (including malformed JSON) gets 422 with an empty body.

## Production guides and what was applied

| Guide | Applied | Not applied, and why |
|---|---|---|
| [Kemal Guide: Deployment and Configuration](https://kemalcr.com/guide/) | `crystal build --release --no-debug`; `KEMAL_ENV=production` at build and run time; configuration from the environment at boot | Request logging: the guide's production example turns it on; AC6 runs every framework with request logging off, so `Kemal.config.logging = false`. Static linking (`--static`): the guide offers it for Alpine containers; on glibc a static Crystal binary is not supported for OpenSSL and DNS, so the build bundles the shared libraries instead. `-Dpreview_mt`: the guide lists it under size tips; it is a preview, and Amber's row runs single-threaded on the one vCPU too |
| [Kemal Guide: SSL](https://kemalcr.com/guide/#ssl) | TLS from the certificate and key files | `Kemal::SSL` / `Kemal.config.ssl` binds through `HTTP::Server#bind_tls`, which sets no TCP_NODELAY; the app binds its own listener instead (below) so TCP_NODELAY is on, as INTERFACE.md requires |
| [Crystal: Performance](https://crystal-lang.org/reference/latest/guides/performance.html) | release build; JSON read into `JSON::Serializable` types and written from one | |
| [crystal build](https://crystal-lang.org/reference/latest/man/crystal/index.html) | `--release --no-debug` | |

TLS settings (the same OpenSSL calls as AC1's D-old listener): TLS 1.2 and older refused
(`NO_TLS_V1_2` and below), TLS 1.3 suites `TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:
TLS_AES_256_GCM_SHA384` with server preference, groups `X25519:P-256`, the handshake in the
connection's fiber. Session tickets stay at OpenSSL's default (two per handshake; AC1's Amber
listener sets one to match Beryl). The listener sets TCP_NODELAY on every accepted connection,
in both modes; keep-alive is on (`HTTP::Server`'s default, no idle timeout).
Also turned off: static file serving (the app has no public folder). Kemal's startup line says
`http://` even in TLS mode: it reads `Kemal.config.ssl`, which this app leaves unset.

## Build and run

```
./build.sh /tmp/out                      # on the load generator, as root
mkdir app && tar -xzf /tmp/out/kemal.tar.gz -C app
PORT=8443 MODE=tls TLS_CERT=cert.pem TLS_KEY=key.pem app/run.sh
PORT=8080 MODE=plain app/run.sh          # 127.0.0.1, behind Caddy
ruby ../smoke.rb --host 127.0.0.1 --port 8443 --name kemal
```
