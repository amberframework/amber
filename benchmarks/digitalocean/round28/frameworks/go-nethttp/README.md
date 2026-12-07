# go-nethttp: Go standard library net/http (Round 28 AC6 peer)

Go 1.27.4 (the latest stable release on 2026-12-04), `net/http` and `crypto/tls` from the standard
library, no third-party modules. It serves the AC6 workload from
[`benchmarks/schema_contract_http_server.cr`](../../../../schema_contract_http_server.cr):
1,000 filler routes `GET /bench/filler/N/{id}`, plus `POST /bench/json-decode-only` and
`POST /bench/validated`.

| File | What it is |
|---|---|
| `main.go` | the server: routes on `http.ServeMux` (Go 1.22+ method and wildcard patterns), P1 decoding into a struct with `DisallowUnknownFields`, RequestContract's rules checked by hand |
| `go.mod` | module file (`go 1.27`, `toolchain go1.27.4`); standard library only, so there is no `go.sum` |
| `build.sh OUT_DIR` | installs Go from the official linux-amd64 tarball (sha256 checked against `framework.json`, fails closed) under `/opt/r28/go-nethttp/toolchain`, builds with `CGO_ENABLED=0 go build -trimpath` from an empty cache, writes `go-nethttp.tar.gz` and `build.json` |
| `run.sh` | `exec`s the server; reads `PORT`, `MODE` (`tls` or `plain`), `TLS_CERT`, `TLS_KEY`, `BIND` |
| `framework.json` | versions, pins, guides, process model (INTERFACE.md) |

## The workload

- P0: `GET /bench/filler/0/1` replies 200, `Content-Type: text/plain`, body `unused`, the bytes
  Amber's filler route sends.
- P1: `POST /bench/validated` decodes the body with `json.Decoder.DisallowUnknownFields` into a
  struct of pointer fields (a missing field is refused, since every field is required), refuses
  trailing data, then checks RequestContract's rules: `request_id` 20..40 characters,
  `account_id` a UUID in the forms Crystal's `UUID.new(String)` accepts (hyphenated, 32 hex
  digits, `urn:uuid:`), `email` the shape of `Amber::Support::TextFormats.loose_email?`,
  `quantity` 1..100, `priority` 1, 2 or 3, `note` at most 200 characters. Valid input gets 200
  with `Content-Type: application/json` and `json.Marshal` of a struct in Amber's field order
  (`request_id, account_id, quantity, active, tag_count`); invalid input (including malformed
  JSON and wrong types) gets 422 with an empty body. Bodies are capped at 1 MiB.

## Production guides and what was applied

| Guide | Applied | Not applied, and why |
|---|---|---|
| [net/http `Server`](https://pkg.go.dev/net/http#Server) | `ReadHeaderTimeout` 10 s; `MaxHeaderBytes` 64 KiB; `ErrorLog` discarded (no per-connection log lines; there is no request log in net/http); `Protocols` HTTP/1.1 only, so ALPN offers `http/1.1` (the T1 transport); `http.MaxBytesReader` 1 MiB on bodies | `ReadTimeout` and `WriteTimeout` stay unset, and `IdleTimeout` is 10 minutes, because the idle-memory cells hold keep-alive connections open for minutes and Amber closes none of them |
| [crypto/tls `Config`](https://pkg.go.dev/crypto/tls#Config) | `MinVersion` and `MaxVersion` TLS 1.3; `CurvePreferences` X25519 then P-256 (this also leaves out Go's default hybrid X25519MLKEM768, which the other servers do not offer) | TLS 1.3 cipher suites cannot be set in Go; Go chooses TLS_AES_128_GCM_SHA256 first on CPUs with AES hardware, which smoke.rb confirms. Session tickets stay at Go's default (one per handshake) |
| [A Guide to the Go Garbage Collector](https://go.dev/doc/gc-guide) | `GOGC` and `GOMEMLIMIT` at their defaults; `GOMAXPROCS` at its default | no memory limit is set: the guide recommends one only when the deployment knows its container limit, and each framework runs at its defaults here |
| [Security Best Practices for Go Developers](https://go.dev/doc/security/best-practices) | the latest patch release; standard library only, so nothing to scan with `govulncheck` beyond the toolchain | |

Socket settings: Go sets `TCP_NODELAY` on every TCP connection by default; HTTP keep-alive is on
by default. Request logging: net/http has none, and none was added.

## Build and run

```
./build.sh /tmp/out                      # on the load generator, as root
mkdir app && tar -xzf /tmp/out/go-nethttp.tar.gz -C app
PORT=8443 MODE=tls TLS_CERT=cert.pem TLS_KEY=key.pem app/run.sh
PORT=8080 MODE=plain app/run.sh          # 127.0.0.1, behind Caddy
ruby ../smoke.rb --host 127.0.0.1 --port 8443 --name go-nethttp
```
