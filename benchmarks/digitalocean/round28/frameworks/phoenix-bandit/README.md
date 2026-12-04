# phoenix-bandit: Phoenix 1.8 on Bandit, as an OTP release

The Phoenix peer for Round 28 AC6 (`../../AC6`, contract in the vault's `AC6/INTERFACE.md`).

| Part | Version | Source |
|---|---|---|
| Erlang/OTP (ERTS 17.1.2, JIT) | 29.1.3 | `otp_src_29.1.3.tar.gz` from the erlang/otp GitHub release, sha256 pinned (the value in that release's `SHA256.txt`), built from source |
| Elixir | 1.20.5 | `elixir-otp-29.zip` from the elixir-lang/elixir GitHub release, sha256 pinned (the release's `.sha256sum`) |
| Hex | 2.7.0 | `builds.hex.pm/installs/1.20.0/hex-2.7.0-otp-29.ez`, sha256 pinned; its sha512 matches the signed Hex install list (`installs/hex.csv`) |
| rebar3 | 3.28.0 | erlang/rebar3 GitHub release, sha256 pinned (the release's published digest) |
| Phoenix / Bandit / Ecto / Jason | 1.8.17 / 1.15.0 / 3.15.0 / 1.4.5 | hex.pm, `app/mix.lock` checksums (15 packages) |

## Build and run

- `build.sh OUT_DIR` (load generator, Ubuntu 24.04 x86_64, root): installs the 46 pinned apt
  packages (each SHA256 must equal the signed index's, and apt may add nothing unlisted), builds
  OTP under `/opt/r28/phoenix-bandit/toolchain/otp` (OpenSSL's libcrypto linked statically into
  the crypto NIF, so the target's libssl version does not matter), unpacks Elixir, installs Hex and
  rebar3 from the pinned files (never `mix local.hex` over the network), then
  `mix deps.get --only prod --check-locked` (Hex checks each package tarball against its
  `mix.lock` checksum; `--check-locked` fails if the lock would change),
  `mix compile --warnings-as-errors` and `mix release`. The release includes ERTS, so the 512 MB
  target needs no Erlang or Elixir and compiles nothing. Writes
  `OUT_DIR/phoenix-bandit.tar.gz` and `OUT_DIR/build.json`.
- `run.sh` (target): `exec`s `release/bin/phoenix_bench start`; the release script `exec`s
  `erlexec`, which `exec`s `beam.smp`, so the run.sh PID is the BEAM. `MODE=tls` serves Bandit's
  own TLS 1.3 listener on `BIND` (default 0.0.0.0); `MODE=plain` serves HTTP/1.1 on `BIND`
  (default 127.0.0.1) for the Caddy row. Elixir's launcher script uses a shell variable named
  `MODE` itself, so run.sh hands the mode to the app as `R28_MODE`.

## The workload

- Routes (`lib/phoenix_bench_web/router.ex`): `GET /bench/filler/N/:id` for N in 0..999, then
  `POST /bench/json-decode-only` and `POST /bench/validated`: 1,002 routes, as
  `benchmarks/schema_contract_http_server.cr` registers them, in the `:api` pipeline.
- P0 (`FillerController`): 200, `text/plain`, body `unused`, as Amber's filler routes reply.
- P1 (`ValidatedController`): `Plug.Parsers` decodes the JSON with Jason; the params go through
  an Ecto embedded schema changeset (`PhoenixBench.RequestContract`) that casts the eight typed
  fields and applies Amber's rules: every field required, request_id length 20..40, account_id a
  UUID (the forms Crystal's `UUID.new` accepts), email in Amber's loose form, quantity in 1..100,
  priority in 1/2/3, tags a list of strings, note at most 200 characters, and no additional
  properties. Valid input gets 200 with Amber's JSON bytes (keys in Amber's order through
  `Jason.OrderedObject`) and `Content-Type: application/json` (no charset parameter); anything
  else gets 422.

## Production guides and what was applied

1. [Phoenix: Introduction to Deployment](https://hexdocs.pm/phoenix/1.8.17/deployment.html)
   - `MIX_ENV=prod`; runtime configuration (`config/runtime.exs`) reads the port, bind address,
     TLS files and `SECRET_KEY_BASE` at boot (run.sh makes a random key when unset).
   - `force_ssl: [rewrite_on: [:x_forwarded_proto]]` as the generator's prod.exs writes it
     (HSTS on TLS; the Caddy row's `X-Forwarded-Proto: https` is honored).
   - Production log level `:warning`, and `config :phoenix, :logger, false`, so no line is
     written per request (request logging off).
2. [Phoenix: Deploying with Releases](https://hexdocs.pm/phoenix/1.8.17/releases.html)
   - `mix release` with ERTS included; dependencies fetched `--only prod`.
   - The endpoint starts because `PHX_SERVER=true` (what `mix phx.gen.release`'s `bin/server`
     sets); the release runs in the foreground with `bin/phoenix_bench start`.
3. [Bandit](https://hexdocs.pm/bandit/1.15.0/Bandit.html) and
   [Bandit.PhoenixAdapter](https://hexdocs.pm/bandit/1.15.0/Bandit.PhoenixAdapter.html)
   - `adapter: Bandit.PhoenixAdapter`; the `https:` keyword list goes to `Bandit.start_link/1`.
   - TLS: `keyfile`/`certfile`, plus `thousand_island_options: [transport_options: ...]` with
     `versions: [:"tlsv1.3"]`, ciphers TLS_AES_128_GCM_SHA256, TLS_CHACHA20_POLY1305_SHA256,
     TLS_AES_256_GCM_SHA384 in that order with `honor_cipher_order: true`,
     `supported_groups: [:x25519, :secp256r1]`, and `nodelay: true`. `cipher_suite: :strong` is
     not used because it also enables TLS 1.2.
   - Thousand Island's defaults otherwise: 100 acceptor processes, 16,384 connections, listen
     backlog 1,024.
4. [Erlang `erl` flags](https://www.erlang.org/doc/apps/erts/erl_cmd.html) (`rel/vm.args.eex`)
   - Schedulers are not forced: the VM counts the CPUs it may use and starts 1 scheduler and
     1 dirty CPU scheduler on the 1-vCPU target.
   - `+sbwt none +sbwtdcpu none +sbwtdio none`: schedulers do not spin while waiting for work.
     On one shared vCPU, spinning bills CPU time to the server without serving a request, which
     the CPU-per-request measurement would count against Phoenix.
   - `RELEASE_DISTRIBUTION=none` (`rel/env.sh.eex`): one standalone node, so no `epmd` process
     runs beside the server and the process tree is the BEAM (plus its `erl_child_setup` helper).

## Guide advice not applied, and why

- The generated endpoint's `Plug.Static`, `Plug.Session` and LiveView socket: an API with no
  assets, cookies or sockets has nothing for them to do. `Plug.RequestId`, `Plug.Telemetry`,
  `Plug.Parsers`, `Plug.MethodOverride` and `Plug.Head` are kept as generated.
- Ecto's Repo and a database: the workload has none; Ecto is used only for the embedded schema.
- HTTP/2 stays enabled (Bandit's default; ALPN offers `h2` and `http/1.1`); the AC6 load runs
  HTTP/1.1 and negotiates it.

## Server process tree and memory

One OS process (`beam.smp`, the run.sh PID) and its `erl_child_setup` port helper. Idle memory
at rest on a fresh s-1vcpu-512mb-10gb target (2026-12-04, 30 s after start, no connections):
157 MiB RSS, 124 MiB PSS, 86 MiB anonymous, 19 threads with MODE=tls (both processes); the same
30 s after a smoke run. Raw files: vault `reports/amber-capacity-2026-12-03/AC6/frameworks-a2/`.
