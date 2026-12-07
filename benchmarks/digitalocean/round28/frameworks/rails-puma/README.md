# rails-puma: Rails 8.1 (API mode) on Puma 8 with YJIT

The Rails peer for Round 28 AC6 (`../../AC6`, contract in the vault's `AC6/INTERFACE.md`).

| Part | Version | Source |
|---|---|---|
| CRuby with YJIT | 4.0.9 | `ruby-4.0.9.tar.xz` from cache.ruby-lang.org, sha256 pinned in `framework.json` (the value ruby-lang.org publishes) |
| Rust for YJIT | rustc 1.75.0 | Ubuntu 24.04 `rustc` package, pinned by version and by its SHA256 in the signed archive index |
| Rails (API mode) | 8.1.4.1 | rubygems.org, `app/Gemfile.lock` CHECKSUMS |
| Puma | 8.1.4 | rubygems.org, `app/Gemfile.lock` CHECKSUMS |
| jemalloc | 5.3.0 (`libjemalloc2`) | Ubuntu 24.04 package, pinned like rustc; the library ships in the tarball |

## Build and run

- `build.sh OUT_DIR` (load generator, Ubuntu 24.04 x86_64, root): installs the 54 pinned apt
  packages (each SHA256 must equal the signed index's, and apt may add nothing unlisted), builds
  Ruby under `/opt/r28/rails-puma/toolchain/ruby` with `--enable-yjit --enable-load-relative`,
  checks YJIT is built in, runs `bundle install` in deployment (frozen) mode against
  `app/Gemfile.lock` (Bundler 4 checks every gem against the lockfile's CHECKSUMS section; the
  build also refuses a lockfile with fewer checksums than gems), boots the app once in
  production to prove eager loading and the 1,002-route table, then writes
  `OUT_DIR/rails-puma.tar.gz` and `OUT_DIR/build.json`. The tarball holds Ruby, the vendored
  gems (native extensions already compiled), `lib/libjemalloc.so.2`, the app and `run.sh`, so the
  512 MB target compiles nothing.
- `run.sh` (target): `exec`s `bundle exec puma -C config/puma.rb`; Bundler loads Puma's
  executable in the same process, so the run.sh PID is the Puma process. `MODE=tls` serves Puma's
  own TLS 1.3 listener on `BIND` (default 0.0.0.0); `MODE=plain` serves HTTP/1.1 on `BIND`
  (default 127.0.0.1) for the Caddy row.

## The workload

- Routes (`config/routes.rb`): `GET /bench/filler/N/:id` for N in 0..999, then
  `POST /bench/json-decode-only` and `POST /bench/validated`: 1,002 routes, as
  `benchmarks/schema_contract_http_server.cr` registers them. The generated `/up` health route is
  removed so the table matches.
- P0 (`Bench::FillerController`): 200, `text/plain`, body `unused`, as Amber's filler routes reply.
- P1 (`Bench::ValidatedController`): strong parameters permit exactly RequestContract's eight
  fields (`tags: []`), with `action_on_unpermitted_parameters = :raise` so an additional property
  is refused; the permitted hash builds `RequestContract` (`app/models/request_contract.rb`,
  ActiveModel::Model with typed ActiveModel::Attributes) whose validations carry Amber's rules:
  request_id length 20..40, account_id a UUID (the forms Crystal's `UUID.new` accepts), email in
  Amber's loose form, quantity an integer in 1..100, active a boolean, priority in 1/2/3, tags a
  list of strings, note at most 200 characters, every field present. Valid input gets 200 with
  Amber's JSON bytes and `Content-Type: application/json` (no charset parameter); anything else
  gets 422. `wrap_parameters` is off for these controllers, so the JSON keys are the record's
  attributes.

## Production guides and what was applied

1. [Rails Guides: Tuning Performance for Deployment](https://guides.rubyonrails.org/tuning_performance_for_deployment.html)
   - One Puma process per CPU core: the target has 1 vCPU, so one process.
   - Threads: the guide's and Rails' default of 3 (`RAILS_MAX_THREADS`), kept.
   - YJIT: on. Rails 8.1 (`load_defaults 8.1`) turns YJIT on at boot in production through
     `config.yjit`; Ruby is built with YJIT so that setting takes effect.
   - Memory allocator: jemalloc, as the guide recommends over glibc malloc's per-thread arenas.
2. [Rails' generated Dockerfile](https://github.com/rails/rails/blob/v8.1.4.1/railties/lib/rails/generators/rails/app/templates/Dockerfile.tt)
   and the generated `config/environments/production.rb` (from `rails new --api --minimal
   --skip-active-record`, Rails 8.1.4.1):
   - `RAILS_ENV=production`, `BUNDLE_DEPLOYMENT=1`, development and test groups left out.
   - `LD_PRELOAD` of `libjemalloc.so.2` (run.sh points it at the copy in the tarball).
   - `eager_load = true`, `assume_ssl = true`, `force_ssl = true` (HSTS header; the Caddy row
     sends `X-Forwarded-Proto: https`) kept as generated.
   - Log level `warn` instead of the generated `info`: Rails writes its per-request
     "Started"/"Completed" lines at info, and the AC6 workload runs with request logging off.
     Puma's own `log_requests` stays off (its default).
   - The secret key base comes from `SECRET_KEY_BASE` (run.sh makes a random one when unset);
     the generated credentials file and master key are not committed.
3. [Puma deployment guide](https://github.com/puma/puma/blob/v8.1.4/docs/deployment/README.md)
   - "Use single mode only if ... you are using MRI but in an environment where only 1 CPU core
     is available": single mode (no `workers`). Cluster mode needs at least 2 cores, so
     `preload_app!` (a cluster-mode setting) does not apply.
   - Threads: the desired concurrent requests per worker; Rails' 3 kept.
4. [Puma README, binding with SSL](https://github.com/puma/puma/blob/v8.1.4/README.md#binding-tcp--sockets)
   - Puma's own TLS listener: `ssl_bind` with the PEM key and certificate, `verify_mode: none`,
     `no_tlsv1_1: true`, `ssl_ciphersuites` with TLS_AES_128_GCM_SHA256 first (Puma always sets
     server cipher preference), `low_latency: true` (TCP_NODELAY, Puma's default, stated).
   - TLS 1.3 only: Puma's highest floor is TLS 1.2 (`no_tlsv1_1`) and it calls
     `SSL_CTX_set_min_proto_version` itself, so `run.sh` sets `OPENSSL_CONF=tls/openssl.cnf`.
     OpenSSL applies its `system_default` section to every context it creates;
     `Protocol = -ALL, TLSv1.3` sets the no-TLS-1.2 option bits, which Puma's later call does not
     clear, and `Groups = X25519:P-256` puts X25519 first. smoke.rb confirms a TLS 1.2-only
     client is refused.
5. [Ruby YJIT documentation](https://docs.ruby-lang.org/en/4.0/yjit/yjit_md.html)
   - Building YJIT needs rustc 1.58.0 or newer: Ubuntu 24.04's rustc 1.75.0, pinned. No
     rustup and no network toolchain download.
   - YJIT's memory size is left at its default.

## Guide advice not applied, and why

- Thruster (`bin/thrust`, the generated Dockerfile's front proxy) and Kamal: the AC6 rows are the
  framework's own TLS server and Caddy in front; a third proxy would be a different row.
- Bootsnap: skipped by `--minimal`; it speeds boot only, and the measured process is long-running.
- `workers :auto` and `preload_app!`: cluster mode; Puma's guide says single mode on one core.
- Sockets backlog: Puma's default (1,024) is kept; the AC6 idle-memory cell holds 1,000
  connections.

## Server process tree and memory

Single mode: one OS process (`ruby`, the run.sh PID) with Puma's thread pool, reactor and
listener threads. Idle memory at rest on a fresh s-1vcpu-512mb-10gb target (2026-12-04, 30 s after start, no
connections): 82 MiB RSS, 77 MiB PSS, 64 MiB anonymous, 8 threads with MODE=tls; 87 MiB RSS
30 s after a smoke run. Raw files: vault `reports/amber-capacity-2026-12-03/AC6/frameworks-a2/`.
