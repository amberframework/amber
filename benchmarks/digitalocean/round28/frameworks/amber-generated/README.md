# Amber as generated (Round 28 AC6)

The "Amber as generated" row: an app made by `amber new --tls` at a pinned amber_cli commit, with
every generated setting kept as generated, plus the two measured endpoints. It answers "what does a
developer get from `amber new` on the smallest droplet", next to the hand-tuned Amber row.

## What build.sh does

1. Installs build-essential and ruby at the versions and SHA256 in `apt-build.txt` (copied from
   `harness/tools.lock.json`'s load-generator lock) through `harness/remote/apt_pinned.sh`.
2. Installs crystal-alpha `1.22.3-incremental-8_2` and minecart `2025.11.25.10_5` from pinned Homebrew
   (`install_toolchain.sh`, which runs `harness/remote/homebrew/install_released_crystal_alpha.sh`
   with the D-new pins, then pours minecart from the `amberframework/amber_cli` tap at its pinned
   commit). Homebrew refuses any bottle whose sha256 differs from its formula at those commits.
3. Builds amber_cli from the source tarball of the commit in `framework.json` (sha256 checked), its
   shards installed by `minecart install --frozen`.
4. Runs `amber new amber_generated --tls --no-deps --skip-agent-setup` with amber_cli `1fb6bb49` (the
   merge of amber_cli#96 on `main`) and changes no generated file. The generated `shard.yml` pins Amber
   `v2.0.0-beta.18` (`7e99952c`); the build stops if it names any other commit. `app/shard.lock` records
   the checksums amber_cli pins for Amber, Grant, asset_pipeline, Beryl and Mica, plus crystal-db's;
   `minecart install --frozen` refuses anything else. `generated-files.sha256` in the tarball lists
   every generated file as `amber new` wrote it.
5. Adds three files the generated app does not have (`drop_in/`), stopping if one would replace a
   generated file:
   - `src/controllers/bench_controller.cr`: P0 (`filler`, 200 `text/plain` "unused") and P1
     (`validated`: the body checked against the schema, 422 when a rule fails, 200
     `application/json` with the acknowledgement as a `JSON::Serializable` struct);
   - `src/schemas/bench_request_schema.cr`: `RequestContract`'s rules from
     `benchmarks/schema_contract_http_server.cr`;
   - `config/bench_routes.cr`: Round 27's 1,000 filler routes (`GET /bench/filler/N/:id`) in the
     generated `lean_read` pipeline and `POST /bench/validated` in the generated `api` pipeline. It
     loads before the generated `config/routes.cr`, so the static block's `get "/*"` stays last.
6. Builds with `crystal-alpha build --release --no-debug --mcpu=x86-64-v2` (AC1's D-new flags) and packs
   the binary with the generated `config/`, `public/` and an empty `db/`.

## The generated settings it runs with

From the generated `config/environments/production.yml` (also in the tarball as
`generated-production.yml`): `server.max_connections: 3000`, `server.keep_alive_timeout_seconds: 60`,
`server.request_head_timeout_seconds: 10`, `server.request_body_timeout_seconds: 30`,
`server.write_timeout_seconds: 30`, `server.listen_backlog: 4096`,
`server.gc_free_space_divisor: 0`, `server.gc_initial_heap_mib: 8`, and `server.ssl` with
`TLS_AES_128_GCM_SHA256` and `x25519` first and `session_ticket_count: 1`. `config/application.cr`
requires `amber/tls` (TLS 1.3 only, on Beryl, ALPN `http/1.1`); the server sets `TCP_NODELAY` and
raises its open file limit to fit `max_connections`, and closes any connection past its wall-clock deadline (head, body, response write, keep-alive wait), and
logs its limit, backlog and deadlines at start.
Production has no request logger.

`run.sh` sets only the environment the generated README names: `AMBER_ENV=production`, the port and
host, a fresh `AMBER_SERVER_SECRET_KEY_BASE`, and, in `MODE=tls`, `AMBER_SERVER_SSL_KEY_FILE` and
`AMBER_SERVER_SSL_CERT_FILE`. In `MODE=plain` it listens on 127.0.0.1 without TLS for the Caddy row;
the generated `server.trusted_proxies` trusts loopback, so Caddy's `X-Forwarded-Proto https` is read.

## Production guides

- [Amber V2 configuration guide](https://github.com/amberframework/amber/blob/7e99952cc5c3643c0c40e947824df8856bb6ec1a/docs/guides/configuration.md):
  applied as `amber new` writes it, nothing added. That is the point of this row.
- [Crystal `crystal build`](https://crystal-lang.org/reference/latest/man/crystal/index.html): `--release
  --no-debug`, plus `--mcpu=x86-64-v2` so a binary built on the load generator runs on the target's CPU.

## Proof so far

This proof predates review 1. The pins above have since moved to amber_cli `1fb6bb49` and Amber
`v2.0.0-beta.18`; the AC6 session that measures this row runs smoke.rb against the build on every pair.

A macOS arm64 build of the same app (amber_cli `c01ca63`, the drop-in files, Amber `cd80613f`, which
has the same server code as `6f49f147`) passed `frameworks/smoke.rb` 17 of 17: P0 and P1 byte for byte
against Amber's reference, every bad P1 answered 422, TLS 1.2 refused, TLS 1.3 with
`TLS_AES_128_GCM_SHA256` and X25519. Steps 4 and 5 of build.sh (the dependency swap, the frozen
install and the drop-in) were run on macOS against the pinned commit and type-check. build.sh itself
has not yet run on Ubuntu.
