# caddy: the TLS 1.3 reverse proxy row (Round 28 AC6)

Caddy 2.11.9 (its current release on 2026-12-04), the official linux-amd64 release binary. In
the Caddy row, Caddy terminates TLS 1.3 with the session certificate and proxies HTTP/1.1 to a
framework's plain listener (`MODE=plain`) on `127.0.0.1:UPSTREAM_PORT`, the way many apps are
deployed.

| File | What it is |
|---|---|
| `Caddyfile` | the committed configuration (below) |
| `build.sh OUT_DIR` | checks the pinned checksums file, then the release tarball against its pinned sha256 and its sha512 line in that file (fails closed), unpacks it under `/opt/r28/caddy/toolchain`, validates the Caddyfile, and packs `caddy.tar.gz` plus `build.json`. Nothing is compiled |
| `run.sh` | `exec`s `caddy run --config Caddyfile --adapter caddyfile`; reads `PORT`, `UPSTREAM_PORT`, `TLS_CERT`, `TLS_KEY`, `BIND` (default `0.0.0.0`) and keeps Caddy's state directories inside the unpacked folder |
| `framework.json` | versions, pins, guides, process model (INTERFACE.md) |

## The Caddyfile

- Global: `admin off` (no admin endpoint), `auto_https off` (the certificate is supplied, not
  obtained), `servers { protocols h1 }` (HTTP/1.1 to the client, the T1 transport), idle timeout
  10 minutes (Caddy's default is 5; the idle-memory cells hold keep-alive connections for
  minutes).
- Site `:{$PORT}`, bound to `{$BIND}`: `tls {$TLS_CERT} {$TLS_KEY}` with `protocols tls1.3
  tls1.3`, `curves x25519 secp256r1`, `alpn http/1.1`.
- `reverse_proxy 127.0.0.1:{$UPSTREAM_PORT}` with `header_up X-Forwarded-Proto https`, the
  production shape Amber trusts from a loopback proxy.
- No `log` directive, so Caddy writes no access log; its own startup lines go to stderr.

## Production guides and what was applied

| Guide | Applied | Not applied, and why |
|---|---|---|
| [Keep Caddy Running](https://caddyserver.com/docs/running) | `caddy run` in the foreground under a supervisor (here the harness, which owns the PID); the official release binary | the systemd unit and the `caddy` user: the harness supervises the process instead |
| [reverse_proxy](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy) | one loopback upstream, `header_up X-Forwarded-Proto https` | transport and upstream keep-alive pool stay at Caddy's defaults (HTTP/1.1, keep-alive on) |
| [tls](https://caddyserver.com/docs/caddyfile/directives/tls) | certificate and key files, TLS 1.3 only, X25519 then P-256, ALPN `http/1.1` | TLS 1.3 cipher suites cannot be set in Caddy (Go's TLS); Go chooses TLS_AES_128_GCM_SHA256 first on AES hardware, which smoke.rb confirms |
| [Global options](https://caddyserver.com/docs/caddyfile/options) | `admin off`, `auto_https off`, `servers` protocols and idle timeout | |

## Run it in front of a framework

```
PORT=8080 MODE=plain app/run.sh &                     # the framework, plain HTTP on 127.0.0.1
PORT=8443 UPSTREAM_PORT=8080 TLS_CERT=cert.pem TLS_KEY=key.pem caddy/run.sh &
ruby ../smoke.rb --host 127.0.0.1 --port 8443 --name caddy-go-nethttp
```
