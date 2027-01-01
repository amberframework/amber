# Configuration

Amber V2 loads typed settings from YAML. [Environment variables](#environment-variable-overrides) can override individual settings. Applications can register custom sections alongside the built-in sections.

## Quick Start

Create `config/environments/development.yml`:

```yaml
name: "my_app"

server:
  host: "localhost"
  port: 3000
  secret_key_base: "" # paste the output of: openssl rand -hex 32

session:
  key: "my_app.session"
  store: "signed_cookie"
  adapter: "memory"

logging:
  severity: "debug"
  colorize: true
```

## Where Amber Finds the Environment File

`AMBER_ENV` names the environment (`development` when it is unset; the name is read in lowercase). Amber reads its settings from `<env>.yml`, or from the encrypted `.<env>.enc` when there is no `<env>.yml`, in the configuration directory. The directory is, in this order:

1. The path the application assigns with `Amber.path = "..."` before the first settings lookup.
2. `$AMBER_ROOT/config/environments` when the `AMBER_ROOT` environment variable is set. A relative `AMBER_ROOT` is read from the working directory.
3. `./config/environments/` in the working directory.

Set `AMBER_ROOT` to the application's root directory when a service manager (systemd, launchd, a container entrypoint) starts the process somewhere else:

```ini
# /etc/systemd/system/my_app.service
[Service]
Environment=AMBER_ENV=production
Environment=AMBER_ROOT=/srv/my_app
ExecStart=/srv/my_app/bin/my_app
```

An encrypted `.<env>.enc` is decrypted with the first key found, in this order:

1. `AMBER_ENCRYPTION_KEY`, when it is set and not blank.
2. `$AMBER_ROOT/.encryption_key`, when `AMBER_ROOT` is set and that file exists.
3. `./.encryption_key` in the working directory.

So the service above finds `/srv/my_app/.encryption_key` without a separate setting. The first key file that exists is the one used: when it is blank, or its key is shorter than 32 bytes, startup stops with an error naming that file rather than trying the next one. When no key is found, startup stops with `Amber::Exceptions::EncryptionKeyMissing`, naming every file it tried:

```text
Encryption key not found. Please set it via '/srv/my_app/.encryption_key' or './.encryption_key' or 'ENV[AMBER_ENCRYPTION_KEY]'.
```

When `AMBER_ROOT` is set but is not a directory the process can enter and read (an empty value, a path that does not exist, a file, a directory without read or without search permission for the process, a path under a directory it may not search, or a symlink loop), the first lookup raises `Amber::Exceptions::AmberRootNotReadable`, a `ConfigurationError`, and the application does not start:

```text
AMBER_ROOT is "/srv/my_ap", which is not a directory this process can enter and read. Set AMBER_ROOT to the application's root directory (the one that holds config/environments), or unset it to look in the working directory.
```

### When the environment file is missing

| Environment | Neither `<env>.yml` nor `.<env>.enc` exists |
|---|---|
| `development`, `test` | One warning naming both paths, then the default settings: `Environment file missing for development at /app/config/environments/development.yml or /app/config/environments/.development.enc. Using default settings.` |
| any other (`production`, `staging`, ...) | The first `Amber.settings` lookup, and `Amber.env = :production`, raise `Amber::Exceptions::EnvironmentFileMissing`, a `ConfigurationError`, and the application does not start |

The refusal names the environment and both paths:

```text
Environment file missing for production: Amber looked for /app/config/environments/production.yml and /app/config/environments/.production.enc. Outside development and test Amber does not start on default settings; add one of these files, or set AMBER_ROOT to the application's root directory.
```

An application that sets everything through `AMBER_*` variables still ships an environment file for each environment it runs in. A V2 file with an empty `server` section is enough, and the variables apply on top of it:

```yaml
# config/environments/production.yml
name: "my_app"
server: {}
```

A refused `Amber.env =` leaves the environment and the loaded settings as they were.

## Configuration Sections

### AppConfig (Top Level)

The `Amber::Configuration::AppConfig` class holds all configuration sections:

| Section | Class | Description |
|---------|-------|-------------|
| `name` | `String` | Application name (default: "Amber_App") |
| `server` | `ServerConfig` | HTTP server settings |
| `database` | `DatabaseConfig` | Database connection |
| `session` | `SessionConfig` | Session management |
| `pubsub` | `PubSubConfig` | WebSocket pub/sub |
| `logging` | `LoggingConfig` | Log output settings |
| `jobs` | `JobsConfig` | Background jobs |
| `mailer` | `MailerConfig` | Email delivery |
| `static` | `StaticConfig` | Static file serving |
| `security_headers` | `SecurityHeadersConfig` | Response headers sent by `Amber::Pipe::SecurityHeaders` |
| `csrf` | `CSRFConfig` | Trusted origins for unsafe browser requests |
| `websockets` | `WebSocketsConfig` | Origins that may open a WebSocket |
| `secrets` | `Hash(String, String)` | Key-value secret storage |

### ServerConfig

```yaml
server:
  host: "0.0.0.0"             # Bind address (default: "localhost")
  port: 3000                   # Listen port (default: 3000)
  port_reuse: true             # Enable SO_REUSEPORT (default: true)
  process_count: 1             # Number of server processes (default: 1)
  secret_key_base: "..."       # Secret for session signing (required in production)
  ssl:                         # Needs require "amber/tls" (see below)
    key_file: "config/ssl/key.pem"   # SSL private key path
    cert_file: "config/ssl/cert.pem" # SSL certificate path
    cipher_suites: ["TLS_AES_128_GCM_SHA256", "TLS_CHACHA20_POLY1305_SHA256", "TLS_AES_256_GCM_SHA384"]  # Most preferred first
    key_exchange_groups: ["X25519MLKEM768", "x25519", "secp256r1"]  # Most preferred first
    session_ticket_count: 1    # Session tickets per full handshake, 0 to 16 (default: 1)
  trusted_proxies:             # Proxies allowed to report the client's scheme
    - "127.0.0.0/8"            # and address (default: loopback only)
    - "::1"
  trusted_proxy_headers: "x-forwarded"  # Headers those proxies write: "x-forwarded" or "forwarded"
  unix_socket: null            # Listen on this UNIX socket path instead of host/port
  gc_initial_heap_mib: 0       # Starting garbage-collector heap in MiB (default: 0 = the collector's own)
  tcp_nodelay: true            # TCP_NODELAY on each accepted connection, plain HTTP and TLS (default: true)
  listen_backlog: 4096         # Connections the kernel queues before the server accepts them (default: 4096)
  max_connections: 0           # Most connections held open at once per process (default: 0 = no limit; Amber CLI after 2.0.21 writes 3000)
  request_head_timeout_seconds: 0  # Deadline for each whole request head (default: 0 = none; Amber CLI after 2.0.21 writes 10)
  request_body_timeout_seconds: 0  # Deadline for each whole request body (default: 0 = none; Amber CLI after 2.0.21 writes 30)
  write_timeout_seconds: 0         # Progress deadline for each response write (default: 0 = none; Amber CLI after 2.0.21 writes 30)
  keep_alive_timeout_seconds: 150  # Idle HTTP/1.1 keep-alive connection closed after this (default: 150; 0 = never); keep it above a pooling proxy's upstream idle timeout
  keep_alive_timeout_under_pressure_seconds: 0  # That wait while 90% of max_connections are open (default: 0 = off)
  gc_free_space_divisor: 0     # Garbage collector's free space divisor (default: 0 = the collector's own, 3)
  gc_max_heap_mib: 0           # Ceiling on the garbage collector's heap in MiB (default: 0 = no ceiling)
  gc_incremental: false        # Incremental, generational collection on Linux (default: false; ignored on macOS)
  gc_pause_target_ms: 0        # With gc_incremental, the length of one collection step (default: 0 = whole collections)
```

#### Serving HTTPS from the app: `require "amber/tls"`

TLS is opt-in. An app made by `amber new` has no
TLS, which suits an app whose TLS ends at a proxy or load balancer. An app
that serves HTTPS itself (`server.ssl`) or sends mail over SMTP TLS adds one
line to
`config/application.cr`, right after `require "amber"` (`amber new --tls`
writes it):

```crystal
require "amber"
require "amber/tls"
```

Without it, a server whose settings ask for TLS stops at start, before it
forks or binds, with `Amber::Exceptions::TLSNotCompiledIn`:

```text
The HTTPS listener (server.ssl.key_file and server.ssl.cert_file) needs TLS, and this app does not require "amber/tls". Add `require "amber/tls"` to config/application.cr to use TLS.
```

`Amber::TLS.compiled_in?` tells you whether the app includes TLS.
With crystal-alpha, the default build uses Beryl for HTTPS and SMTP.
It links neither libssl nor libcrypto.
On stock Crystal, add `-Dwithout_openssl` to keep the standard library from linking them.

Both HTTPS backends require TLS 1.3.
Set `server.ssl.cert_file` to the PEM chain with the leaf certificate first.
Set `server.ssl.key_file` to the PEM private key.
Beryl takes P-256, RSA of 2,048 to 4,096 bits, or Ed25519 keys.
The listener offers `h2` and `http/1.1` when HTTP/2 is enabled.
Otherwise it offers only `http/1.1`.

Choose the supported OpenSSL fallback if your [mail server](mailer.md#smtpadapter) requires TLS 1.2.
It switches both the HTTPS listener and SMTP.
The HTTP/2 client keeps using Beryl.
Install `libssl-dev` on Ubuntu or Homebrew's `openssl@4` on macOS.
For an app with entry point `src/my_app.cr`, use this build command.

```sh
crystal-alpha build src/my_app.cr -Duse_openssl
```

The fallback applies the same listener settings.
When HTTPS is enabled, Amber checks the cipher suites, key exchange groups,
ticket count, certificate and key before it starts jobs or binds the listener.
With several processes, the parent checks them before it starts any workers.
If the selected build refuses a value or cannot load a file, the process exits
with an error naming the setting.
For example, Ubuntu 24.04 ships OpenSSL 3.0, which cannot offer the default
`X25519MLKEM768` group.
To use classical groups on that system, set the list explicitly.

```yaml
server:
  ssl:
    key_exchange_groups: [x25519, secp256r1]
```

Keep Beryl or use an OpenSSL installation that supports the hybrid group if you require it.
The build flag changes nothing about TLS to your database.

An app that still carries `-Duse_openssl` from beta.16 builds with OpenSSL again.
Drop the flag to stay on Beryl.
If its database uses client certificates, which beta.16 served
only with `-Duse_openssl`, it moves to Grant 0.30.0 for PostgreSQL
(`sslcert` and `sslkey` on Beryl) or, for MySQL, to crystal-mysql 0.19.0 on
beta.17, 0.20.0 on beta.18, 0.21.0 on beta.19 and 0.21.1 on beta.20 through beta.22
(`ssl-cert` and `ssl-key` on Beryl).
[The beta.23 MySQL steps](../../RELEASE_NOTES_V2_BETA23.md#mysql-apps) moved apps using Grant 0.32.1
to crystal-mysql 0.22.0 so both shards used crystal-db 0.15.0.
For [beta.26.1](../../RELEASE_NOTES_V2_BETA26_1.md#apps-with-grant-or-asset_pipeline),
every MySQL app pins crystal-mysql 0.22.2 and [updates `mysql` with Amber](../getting-started.md#create-the-application)
so all shards use Beryl 0.2.14.

Set `server.ssl.key_file` and `server.ssl.cert_file` together, or neither of
them. With one missing, or present but empty, the server stops at start and
names it. An environment variable that is set to nothing counts as empty, so
unset `AMBER_SERVER_SSL_KEY_FILE` and `AMBER_SERVER_SSL_CERT_FILE` in an app
that serves plain HTTP:

```text
server.ssl.cert_file is not set; HTTPS needs both server.ssl.key_file and server.ssl.cert_file. Set both, or leave both out to serve plain HTTP
```

#### Running behind a TLS-terminating proxy

When Caddy, nginx, a cloud load balancer, or a CDN terminates TLS and
forwards plain HTTP to Amber, the connection Amber sees is HTTP. Amber
decides whether a request is HTTPS with one method, `request.https?` (and
`request.scheme`), and everything that depends on the answer uses it,
including whether the cookie jar emits `Secure` cookies such as the session
and CSRF cookies.

`request.https?` is `true` when Amber terminates TLS itself (`server.ssl`),
or when the request's immediate peer matches an entry in
`server.trusted_proxies` and that proxy reported `https`.

Amber reads only the header family your proxies write, named by
`server.trusted_proxy_headers`:

| `trusted_proxy_headers` | Scheme from | Client address from | Proxies |
|-------------------------|-------------|---------------------|---------|
| `"x-forwarded"` (default) | the last `X-Forwarded-Proto` value | `X-Forwarded-For` | Caddy, nginx, HAProxy, cloud load balancers, Cloudflare |
| `"forwarded"` | the `proto=` of the last `Forwarded` element (RFC 7239) | `Forwarded: for=` | proxies configured to write RFC 7239 `Forwarded` |

A proxy rewrites only the family it manages and passes the other one
through from the client unchanged, so believing both would let a client
choose its own scheme and address. Each proxy appends its value to the end
of its header, so Amber reads the last one, which is the value the trusted
hop wrote. A missing header, or a value other than `http` or `https`, keeps
the connection's own scheme. Amber reads no other header for the scheme,
including the CGI-style `HTTPS: on`. Requests from any other peer keep their
real scheme, whatever headers they carry.

Entries are IP addresses or CIDR blocks of your proxies. Pick the list for
your deployment:

| Deployment | `trusted_proxies` |
|------------|-------------------|
| Caddy or nginx on the same host, forwarding to `127.0.0.1` | default (loopback) |
| Proxy in another container or host on a private network | that network, e.g. `"10.0.0.0/8"` |
| Platform router that is the only route to the app (e.g. DigitalOcean App Platform) | the private network the router connects from; log `request.remote_address` once to see it |
| Cloudflare in front of Caddy on the host | default; configure Caddy as shown below |

The loopback default trusts every process on the host, not only the proxy:
any local program that connects to Amber's port directly can set its own
scheme and client address. That is sound on a host or container that runs
only your application and its proxy. On a host shared with other users or
untrusted programs, set `server.unix_socket` instead, so only the proxy's
user or group can connect, or set `trusted_proxies` to `[]` and send the
proxy's traffic over an address only it can reach.

List only addresses your proxies use. An entry that covers every address
(`"0.0.0.0/0"`, `"::/0"`) is rejected: every client would become a trusted
proxy. A block that clients share with your proxies has the same effect for
those clients, so keep it as narrow as the proxies' own addresses.

The same rule decides the client's IP address, `request.client_ip` (which
the `Amber::Pipe::ClientIp` pipe stores in `context.client_ip`). From an
untrusted peer it is the peer's own address, and forwarding headers are
ignored. From a trusted proxy Amber reads the hops in the configured header
(`X-Forwarded-For`, or `Forwarded: for=`) from the right, skips every hop
that is itself a trusted proxy, and returns the first one that is not; a
spoofed leftmost entry is never reached. A hop that is not exactly an IP
address, with an optional port, ends the walk, and the nearest verified
address is used. When every hop is a trusted proxy, the farthest one is the
client. An empty hop also ends the walk.

When a CDN such as Cloudflare sits in front of Caddy, Caddy is Amber's only
peer, so the CDN's own headers reach Amber only as Caddy passes them on.
Let Caddy decide who the client is, and keep Amber's loopback default:

```caddyfile
{
  servers {
    trusted_proxies static <Cloudflare's published IP ranges>
    client_ip_headers Cf-Connecting-Ip
  }
}

example.com {
  reverse_proxy 127.0.0.1:3000 {
    header_up X-Forwarded-For {client_ip}
  }
}
```

With Cloudflare's ranges trusted, Caddy resolves `{client_ip}` to the
visitor and keeps the `X-Forwarded-Proto` Cloudflare sent; a client that
reaches Caddy directly gets its own address and scheme. Use Cloudflare's Full
(strict) TLS mode so the hop from Cloudflare to Caddy is HTTPS too.

`ClientIp.new(["X-Real-IP"])` reads a named header instead, under the same
rule. Name a header only when your proxy sets it on every request, which
overwrites any value a client sent (for Caddy, `header_up X-Real-IP
{client_ip}`); a proxy passes other headers through from the client
unchanged.

To put the proxy on a UNIX socket instead of loopback TCP, set
`server.unix_socket` (for Caddy, `reverse_proxy unix//run/app.sock`). While
it is set, every UNIX socket peer counts as a trusted proxy: the connection
is local by construction and the socket file's permissions decide who may
open it. Amber creates the socket with mode `0660`, so only its own user and
group can connect: run the proxy as the application's user, or add the
proxy's user to the application's group (for nginx on Debian, `www-data`).
Put the socket in a directory the application owns, such as `/run/app/`,
rather than a shared one like `/tmp`. The `<socket>.lock` file beside it is
created at mode `0600`; a lock file another user owns or other users may
open, or a lock another process holds for more than 10 seconds, fails the start with
`Socket::BindError`. UNIX sockets are not supported on Windows, and these
three `server` settings need the V2 settings format: a flat V1 file that
sets one, directly or through an `AMBER_SERVER_*` variable, fails the boot. A
socket file left behind by a stopped
server is replaced at boot;
a socket another running server still accepts connections on is not, and the
start fails with `Socket::BindError`. It cannot be combined with
`server.ssl` or a `process_count` above 1; the server checks this before it
forks or binds.

Set the list in YAML, in `config/settings.cr`
(`settings.server.trusted_proxies = ["127.0.0.1", "10.0.0.0/8"]`), or with
the comma-separated `AMBER_SERVER_TRUSTED_PROXIES` environment variable. An
empty value trusts no proxy. The list is replaced, not edited in place:
`trusted_proxies` returns a copy, so assign a new array to change it. Each
entry is checked when the settings load or the list is assigned.

Validation rules:
- `port` must be between 1 and 65535
- `process_count` must be at least 1
- `secret_key_base` must be set in production, to more than spaces
- `secret_key_base` should be at least 32 characters when set
- SSL files must exist when SSL is enabled
- every `trusted_proxies` entry must be an IP address or CIDR block that does
  not cover every address, checked when the settings load or the list is
  assigned
- `trusted_proxy_headers` must be `"x-forwarded"` or `"forwarded"`, checked
  the same way
- `unix_socket` cannot be combined with `ssl` or a `process_count` above 1,
  checked by `validate!` and again when the server starts
- `gc_initial_heap_mib` must be 0 or more
- `gc_free_space_divisor` must be 0 or more
- `gc_max_heap_mib` must be 0 (no ceiling) or more, and at least
  `gc_initial_heap_mib` when both are set
- `gc_pause_target_ms` must be 0 or more
- `listen_backlog` must be between 1 and 65535
- `max_connections` must be between 0 (no limit) and 2147483647 (`Int32::MAX`)
- `keep_alive_timeout_seconds`, `keep_alive_timeout_under_pressure_seconds`,
  `request_head_timeout_seconds`, `request_body_timeout_seconds` and
  `write_timeout_seconds` must be 0 (none) or more
- these connection settings, `gc_free_space_divisor`, `gc_max_heap_mib`,
  `gc_pause_target_ms`, `listen_backlog` and the `ssl` lists are checked by
  `validate!` and again when the server starts, so
  a value changed in `config/settings.cr` is checked too
- `ssl.cipher_suites` and `ssl.key_exchange_groups` must each name at least
  one entry, all from the lists above; `ssl.session_ticket_count` must be
  between 0 and 16

`gc_initial_heap_mib` is the size the server grows the garbage collector's heap
to before it takes requests, in every server process. Boehm GC starts with a
heap of a few hundred KiB and collects more often while its heap is small, so
a busy server pays for many early collections until the heap has grown. New
apps generated by Amber CLI set it to 16 in every environment file.
A heap that is already larger, for example because `GC_INITIAL_HEAP_SIZE` is
set, is left as it is, and 0 leaves the collector's own starting size.

`tcp_nodelay` sets `TCP_NODELAY` on every connection the server accepts on
`host` and `port`, over plain HTTP and over TLS. A small write, such as a
WebSocket message or a short response, then goes out at once. With it off,
the kernel holds a small write until the peer acknowledges the one before,
and a Linux peer delays its acknowledgment 40 ms or more: a game relay on
Linux that writes about 34 small messages a second per socket measured
about 35 ms more p95 latency per message with it off. Turn it off only for
a server that sends few, large responses. It has no effect on
`unix_socket`.

`max_connections` caps the connections one server process holds open at
once, over plain HTTP, TLS and `unix_socket` together. At the limit the
server stops accepting: new clients wait in the kernel's listen backlog,
where each costs a few hundred bytes of kernel memory, until an open
connection closes. The framework default is 0, no limit, as before the
setting existed. Apps generated by the Amber CLI release that pins this
Amber will write 3,000 (Amber CLI 2.0.21 does not), which fits the
smallest DigitalOcean droplet (1 vCPU, 512 MB) serving TLS: in Round 28
(AC1) an idle TLS connection on Beryl cost the process about 61 KiB (37 KiB
of it is plain HTTP's), the droplet had room for about 3,900 to 4,300 of
them, and a server holding 4,500 was killed for running out of memory a few
minutes later. Raise it on a bigger machine. When it is above 0, the server
raises its soft open file limit to `max_connections` + 256 at start
(systemd starts services with a soft limit of 1,024), up to the hard limit.
On macOS, which refuses a soft limit above `kern.maxfilesperproc` even when
the hard limit reads as unlimited, it tries that ceiling next. When the
limit it reaches is still too low, the server logs one warning and lowers
its connection limit to fit: the open file limit less 256 (or less a
quarter of a smaller limit), so accepts never fail with "Too many open
files".

A limit needs the deadlines, or slow and idle clients can hold every slot.
Each connection has one wall-clock deadline at a time, set by what it is
doing, and one reaper fiber per server, checking about every 250 ms, shuts
down the TCP socket of any connection past its deadline (shutdown(2) both
ways, in a fiber of its own, so a connection that stopped reading cannot
hold the reaper up) and logs it once at debug level. The deadline does
not depend on how the IO underneath reads or writes: a client that sends a
byte at a time, in plain HTTP or inside a TLS record, cannot stretch it.

- `request_head_timeout_seconds` bounds a whole request head: from accept
  for a connection's first request (its TLS handshake and HTTP/2 detection
  included), and from the first byte of each later request.
- `request_body_timeout_seconds` bounds a whole request body, from the end
  of its head, so a slow POST is closed at the deadline. A body read that
  the deadline ends raises `HTTP::Server::ClientError` in the app, over
  HTTP and HTTPS alike, so an action never takes the bytes received so far
  for the whole body. `Amber::Pipe::Error` and the schema body parsers
  (JSON, forms, CBOR, COSE, registered parsers) let that error through to
  the server, which ends the connection quietly, with no 400 or 500 logged.
  The deadline covers the whole wait for the body, so the app must start
  reading the body within it: a body first read after the deadline is
  refused even when every byte has arrived, and the request is dropped
  with no response. A `before_action` that waits longer than
  `request_body_timeout_seconds` (on an external call or a lock, say)
  before the action reads `params` has that effect; read the body first,
  or raise the deadline for that app.
- `write_timeout_seconds` is a progress deadline for each response: it
  starts at the response's first write and is extended by the write timeout
  each time the client accepts another 64 KiB. A large download or a stream
  that keeps moving goes on for as long as it moves; a client that stops
  reading, or reads slower than 64 KiB per write timeout (about 2 KiB/s at
  30 seconds), is closed. A `100 Continue` sent while the body is read
  starts no response deadline.
- `keep_alive_timeout_seconds` bounds the wait for the first byte of the
  next request on a keep-alive connection, and, when
  `request_head_timeout_seconds` is 0, how long a new connection may take
  to send its first request, so a client that connects and never sends one
  is closed too. It is the one deadline on by default: 150 seconds. When it
  is 0, the wait for the next request uses `request_head_timeout_seconds`,
  and with both at 0 an idle connection is held for as long as its client
  keeps it open.
- `keep_alive_timeout_under_pressure_seconds` replaces that wait while the
  server holds at least 90% of `max_connections` open: the reaper then
  closes every keep-alive connection that has waited longer than this for
  its next request, so idle browsers give their slots to new clients
  waiting in the listen backlog. It needs `max_connections` above 0, and is
  off at 0, the default. A public front with `max_connections: 2000` and
  `keep_alive_timeout_seconds: 905` might set 5.

The head, body and write deadlines are 0 (none) by default, and
`keep_alive_timeout_seconds` is 150. Amber CLI releases through 2.0.21
write none of these settings into the apps they generate, so those apps run
on these defaults.

Through 2.0.0-beta.18 the keep-alive default was 0: an app that set none of
these settings held every idle HTTP/1.1 connection for as long as its client
kept it open, forever if the client never closed it (amber#1539). From this
release such an app closes an idle connection after 150 seconds. Set
`keep_alive_timeout_seconds: 0` to keep the old behavior.

**Behind a proxy that pools upstream connections, the proxy's idle timeout
must be shorter than Amber's keep-alive timeout.** A reverse proxy or load
balancer that keeps idle connections to Amber open for reuse can send a
request on one at the moment Amber closes it. The proxy then answers the
client with a 502 for any request it cannot safely retry (a POST or PATCH,
say). The proxy has to give up an idle upstream connection before Amber
does. The default of 150 seconds sits above the defaults of the common
proxies, except Cloudflare's fixed 900 seconds toward an origin it reaches
directly:

| Proxy | Upstream idle timeout (default) | With Amber's default |
|---|---|---|
| Caddy `reverse_proxy` | `keepalive`, 2 minutes ([docs](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy)) | safe: 120 s < 150 s |
| nginx `upstream` block | `keepalive_timeout`, 60 s; since nginx 1.29.7 upstream keep-alive is on by default ([docs](https://nginx.org/en/docs/http/ngx_http_upstream_module.html)) | safe: 60 s < 150 s |
| AWS Application Load Balancer | connection idle timeout, 60 s, settable from 1 to 4,000 s ([docs](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/edit-load-balancer-attributes.html)) | safe: 60 s < 150 s |
| Cloudflare, proxying straight to Amber | Proxy Idle Timeout, 900 s, fixed; it answers 520 at the limit ([docs](https://developers.cloudflare.com/fundamentals/reference/connection-limits/)) | raise Amber's: `keep_alive_timeout_seconds: 905` or more |
| Cloudflare in front of Caddy | Amber's peer is Caddy, so Caddy's `keepalive`, 2 minutes | safe: 120 s < 150 s |

When you raise the proxy's timeout, raise Amber's above it: an ALB set to
300 seconds needs `keep_alive_timeout_seconds: 310` or more (AWS's own
guidance is that the application's idle timeout be larger than the load
balancer's), and Caddy with `keepalive 5m` needs 310 or more. When you lower
Amber's below 150, keep it above the proxy's: behind Caddy's 2 minutes, 130
is the floor. Cloudflare's 900 seconds cannot be changed, so an app that
Cloudflare reaches directly sets `keep_alive_timeout_seconds: 905` or more,
with `max_connections` and `keep_alive_timeout_under_pressure_seconds` as in
the example above (`max_connections: 2000`,
`keep_alive_timeout_under_pressure_seconds: 5`), so idle Cloudflare
connections give up their slots when the server is busy. With Caddy between
Cloudflare and Amber, Amber faces only Caddy's 2-minute pool, and 150 is
safe. The same holds for any proxy, CDN or load balancer that reuses
connections to its origin.

Within those bounds, 150 seconds stays under how long browsers hold an
idle socket (Chrome about 300 seconds), so a burst of visitors who leave
stops costing memory (57 to 61 KiB for each idle TLS connection on Beryl) a
few minutes later instead of whenever each browser gives up. It is shorter
than `server.http2.idle_timeout_seconds` (300) on purpose: an idle HTTP/2
connection carries every stream a browser opens to the origin, while a
browser opens up to six HTTP/1.1 connections to each origin, so idle
HTTP/1.1 connections cost up to six times as much per visitor.

Every server Amber builds applies these settings, on every listener it
binds: an HTTP/1.1-only server (`server.http2.enabled: false`) and the
server that also speaks HTTP/2 alike. A program that binds its own
listeners, such as a plain listener and a TLS listener in one process,
builds its server with `Amber::Server::BuildHTTPServer` and binds every
listener on it, rather than calling `Amber::HTTP2::DualProtocolServer.new`
or `HTTP::Server.new` itself:

```crystal
handler = HTTP::Server.build_middleware([guard, Amber::Server.instance.handler] of HTTP::Handler)
server = Amber::Server::BuildHTTPServer.new(handler, Amber.settings.server).perform
Amber::Server.bind_tcp_listener(server, "127.0.0.1", 3000, true, true)
Amber::TLS::Backend.bind_listener(server, "0.0.0.0", 2053, key_file, cert_file, true, true)
server.listen
```

`BuildHTTPServer` checks the [application secret](#the-application-secret)
and the connection settings, raises the open file
limit for `max_connections`, maps the request slot pool, logs the limits,
and returns the server; one connection limit covers every listener bound
to it. Each listener holds one connection slot while it waits to accept, so
every idle listener but the one accepting keeps a slot parked: with k
listeners, a busy one serves at most `max_connections - (k - 1)`
connections at once. `max_connections` must be at least the number of
listeners; binding more listeners than that raises
`Amber::Exceptions::ConfigurationError`, because the idle ones would hold
every slot. Slots that waiting listeners hold do not count toward the 90%
that turns on `keep_alive_timeout_under_pressure_seconds`.
`DualProtocolServer.new(handler, http2_settings)` built directly
applies the default keep-alive timeout alone; pass
`timeouts: Amber::Server::ConnectionTimeouts.new` for none. A closed connection's slot comes back at once. The app's own work
on a request has no deadline. A connection upgraded to a WebSocket has no
deadline from these settings from then on (its own ping and close rules
apply), and an HTTP/2 connection runs under `server.http2`'s own timeouts
once it is recognized. A WebSocket upgrade request that has a body, as
the server parsed it (a `Content-Length` above 0, given once or repeated,
or chunked), is answered 400 and closed: RFC
6455's handshake is a GET with no body, and skipping a body before the
handoff would have no deadline. TLS handshakes also have Beryl's own
10-second limit.

For HTTP/1.1 request bodies Amber decodes a single `chunked` transfer coding
in any letter case. It checks `Transfer-Encoding` lines in order. An empty
value, a missing final `chunked`, a repeated `chunked`, or a simultaneous
`Content-Length` gets 400 Bad Request. An unsupported coding followed by
`chunked` gets 501 Not Implemented. HTTP/1.0 rejects any `Transfer-Encoding`
with 400. Each refusal closes the connection before an action runs.

At start the server logs the settings it runs with, for example:
`Connections: limit 3000, listen backlog 4096, keep-alive idle timeout 150s,
request head deadline 10s, request body deadline 30s, response write
deadline 30s`.

`listen_backlog` is the listen backlog of the TCP, TLS and `unix_socket`
listeners. Crystal's own default is 128; a burst of new clients overflows
it, and Linux then drops their connection attempts, which retry a second or
more later. Linux caps the value at `net.core.somaxconn` (4,096 since kernel
5.4) and macOS at `kern.ipc.somaxconn` (128 by default).

`gc_free_space_divisor` sets Boehm GC's free space divisor before the server
takes requests. The collector runs again once the program has allocated
about heap size / divisor; 1 lets the heap grow to about twice the live data
first. On a game relay in Round 28 (AC5), 1 cut collections by 60% and p99
delivery latency by 19% to 61%, for 12 to 25 MiB more memory. 0 leaves the
collector's own divisor, 3, or what `GC_FREE_SPACE_DIVISOR` set.

`gc_max_heap_mib` caps the collector's heap. Once the heap is at the cap and
a collection frees too little, the next allocation fails and the process
stops with an out of memory error, so its supervisor restarts it; without a
cap the heap keeps growing until the kernel's out of memory killer picks a
process, which on a small machine may be the database. Set it well above the
heap the app needs at its busiest. 0 sets no cap (or leaves what
`GC_MAXIMUM_HEAP_SIZE` set).

`gc_incremental` turns on Boehm GC's incremental, generational mode, so most
collections mark only the objects that changed since the last one.
`gc_pause_target_ms` then splits each collection into steps of about that
many milliseconds; 0 keeps whole collections, and a pause target set while
`gc_incremental` is off does nothing (a warning at start says so). On macOS
the setting is ignored with a warning: there the collector learns of page
writes through Mach exceptions, and a program in this mode spun in its
first collection. The collector also refuses the mode when its heap already
holds 32,768 memory pages (128 MiB with 4 KiB pages). Amber turns the mode on
before it grows the heap to `gc_initial_heap_mib`, so only memory the app took
before the server started counts, and a refusal logs a warning with the heap
size. On Linux it has been measured on x86-64 only; on arm64
the collector tracks writes by write-protecting pages instead, a path no
measurement or CI run has covered. It is off by default; measure before
turning it on.

Measured on a game relay in Round 28 (AC11, sessions ac11gc-202612042205
and ac11gccmp-202612042320; [results and raw data](https://github.com/amberframework/amber/blob/5233d27040e4605e702bd3c0c2fe204bdf55c010/benchmarks/digitalocean/round28/AC11/GC_RESULTS.md)): a
$4 droplet (1 vCPU, 512 MiB) relaying WebSockets over TLS 1.3 for 300 and
600 players in rooms of 4. Once the relay allocated 10.6 bytes per relayed
message at 600 players instead of 4,914 (in process, without TLS or the
network: 0.7 bytes against 5,238), its collector ran once in 18
measured minutes at 600 players instead of 61 times a minute, and p99
delivery fell from 31.7 ms to 6.9 ms. With so little garbage the other
settings bought nothing: `gc_free_space_divisor: 1` and
`gc_initial_heap_mib: 32` added 11 to 18 MiB of heap, and `gc_incremental`
(with or without a 5 ms `gc_pause_target_ms`) added about one collection a
minute with 9 to 17 ms pauses. The relay ships `gc_max_heap_mib: 192`,
about four times its 50 MiB peak heap at 600 players, and leaves the rest
at their defaults. An app that allocates per request, like that relay
before the change (collections every second, pauses of 20 to 66 ms at 600
players), gains more from `gc_free_space_divisor: 1`: AC5 measured 60%
fewer collections there.

Every `gc_*` setting is applied by `Amber::Server#start`, in each server
process, before the first request. A program that binds its own listeners
instead of calling `start` applies them with
`Amber::Server::ApplyCollectorSettings.new(Amber.settings.server).perform`.

`ssl.cipher_suites` and `ssl.key_exchange_groups` set the HTTPS listener's
preferences within TLS 1.3: the server picks the first entry of its own list
that the client offers. AES-128-GCM comes first by default, the cheapest
cipher per record on x86_64 and arm64 servers. The key exchange groups are
`X25519MLKEM768` (the post-quantum hybrid of ML-KEM-768 and X25519, which
current browsers and Cloudflare offer first), then `x25519`, then
`secp256r1`. A client that supports the hybrid but sent no key share for it
gets one HelloRetryRequest; a client that does not list it gets X25519 in
the same round trip. An app that wants classical groups only lists `x25519`
and `secp256r1`. `ssl.session_ticket_count` is how many session tickets the
server sends after a full handshake, so a returning client can resume
without one; one is enough for a browser, and each extra ticket is another
record on every new connection. The listener offers ALPN as `server.http2` below describes (`h2` and
`http/1.1`, or `http/1.1` alone with HTTP/2 off) and sets `TCP_NODELAY`
(`tcp_nodelay`).

#### HTTP/2: `server.http2`

The server speaks HTTP/2 (RFC 9113) by default, next to HTTP/1.1 on the
same listener:

- over TLS (`require "amber/tls"`), it offers `h2` and `http/1.1` in ALPN
  and serves what the client picks; a client that offers no ALPN gets
  HTTP/1.1;
- on a plain TCP listener or `unix_socket`, a connection that opens with
  the HTTP/2 preface is served as HTTP/2 ("prior knowledge" h2c, which a
  proxy such as Caddy speaks with `transport http { versions h2c }`), and
  any other connection as HTTP/1.1.

Every HTTP/2 request reaches the app's pipeline as an ordinary
`HTTP::Server::Context`: pipes, controllers and the page cache work as
they do for HTTP/1.1. The request reports `HTTP/1.1` as its version,
because stdlib knows no other.

For an HTTP/2 response, use a final status such as 200. Status 101 belongs
to HTTP/1.1 upgrades. Keep CR, LF and NUL out of field values, and use
only regular fields in trailers. Mica checks the fields when sending, so
even a value changed after assignment can cause a stream reset. Other
streams on the connection stay open.

Set `Content-Length` only when you know the exact number of body bytes.
For example, if an action declares five bytes and writes six, Amber sends
at most the first five and resets the stream with `INTERNAL_ERROR`.
Mica also checks the length before sending DATA on the underlying stream.

```yaml
server:
  http2:
    enabled: true                 # false: HTTP/1.1 only (no h2 in ALPN, no h2c)
    h2c: true                     # prior-knowledge HTTP/2 on plaintext listeners
    extended_connect: true        # WebSockets over HTTP/2 (RFC 8441); false: browsers use HTTP/1.1 for them
    limits: public_server         # or internal_server, behind a proxy you run
    # max_concurrent_streams: 100       unset: the preset's (100 or 250)
    # initial_window_size: 65535        unset: the preset's (64 KiB or 1 MiB)
    # connection_window_size: 1048576   unset: the preset's (1 MiB or 16 MiB)
    # header_table_size: 4096           unset: the preset's (4 KiB); 0 turns the HPACK dynamic table off
    # max_header_list_bytes: 16384      unset: the preset's (16 KiB or 64 KiB)
    # max_streams_per_connection: 10000 unset: the preset's (10,000 or 1,000,000)
    preface_timeout_seconds: 10   # a begun preface, and the first SETTINGS
    header_timeout_seconds: 10    # a started frame or header block, while no request is open
    idle_timeout_seconds: 300     # no open request and no frames: GOAWAY, close
    ping_timeout_seconds: 20      # silent client with open requests: PING, then close if unanswered;
                                  # also how long one write may wait on a client that takes no bytes
    drain_timeout_seconds: 30     # graceful shutdown: open requests get this long to finish
```

Each timeout is above 0 and at most 86400 seconds (one day). A value
above one day raises `Amber::Exceptions::ConfigurationError` naming the
setting when the settings load or its setter runs; 0 or below raises it
when the settings load (`validate!`).

`initial_window_size`, `connection_window_size` and `max_header_list_bytes`
are byte counts (`UInt32`) of at most 2147483647, the largest flow-control
window RFC 9113 allows. The windows start from 1 and 65535, and
`max_header_list_bytes` from 1. A negative value, or one outside the range,
raises `Amber::Exceptions::ConfigurationError` naming the setting as the
YAML or its `AMBER_SERVER_HTTP2_*` variable loads, and `validate!` refuses
one set in code.

On a plaintext listener with `h2c` on, a new connection's first bytes are
awaited exactly as an HTTP/1.1 connection awaits its first request, with
no HTTP/2 deadline. Once those bytes begin the HTTP/2 preface, the rest of
the preface must arrive within `preface_timeout_seconds`. An HTTP/1.1
client that waits before its first request is served as before.

A connection that closes in good order (drained, or after the client's
own GOAWAY) sends every queued byte, however slowly the client reads,
within `drain_timeout_seconds` during a drain; then it half-closes and
waits up to one second for the client to close before closing itself, so
the client reads every frame. A connection closed by force (a timeout, an
error, the drain timeout) is shut down one second after it starts
closing. A write blocked on a client that takes no bytes fails after
`ping_timeout_seconds`, so a client that never reads cannot keep a
connection open.

WebSockets ride HTTP/2 as well (RFC 8441 extended CONNECT), with
`extended_connect: true`, the default while HTTP/2 is on. The server
advertises SETTINGS_ENABLE_CONNECT_PROTOCOL, and a browser that has an
HTTP/2 connection to the app opens `new WebSocket("wss://...")` as one
more stream on it (a CONNECT with `:protocol websocket`) instead of a new
HTTP/1.1 connection. The stream reaches the same `websocket` routes,
constraints, `ClientSocket` and channels as an HTTP/1.1 Upgrade; the
handshake is answered `200` instead of `101`, and the WebSocket frames
travel in DATA frames under HTTP/2 flow control. Closing the WebSocket
ends the stream; the connection's other requests and WebSockets go on.

The route lookup treats the handshake as the `GET` an HTTP/1.1 handshake
is, so a socket path is held to the constraint of an HTTP route on the
same path over both transports. `context.request.method` still reads
`CONNECT` over HTTP/2 (and `GET` over HTTP/1.1); test
`context.websocket?` rather than the method. A send to a WebSocket whose
client takes no bytes (its stream window stays shut) waits at most
`ping_timeout_seconds`; then the stream is reset and the send raises
`IO::Error`, which a broadcast skips, so the topic's other subscribers
still receive it. When the server shuts down, each WebSocket on an
HTTP/2 connection is closed with 1001 (Going Away) at once, and its
stream ends when the client answers, well before `drain_timeout_seconds`.

A request with `Expect: 100-continue` gets a `100` response when the
handler first reads its body, unless the final response has already
begun.

On shutdown (`SIGINT`, or `HTTP::Server#close`) each HTTP/2 connection
drains in two steps: GOAWAY with the largest stream id and a PING, then,
when the PING returns, GOAWAY with the last stream the server accepted.
Requests already accepted finish; the client retries the rest on a new
connection. The server stops once the connections have closed, or once
`drain_timeout_seconds` has passed and the rest were reset.

The limits answer the known HTTP/2 attacks (Rapid Reset, CONTINUATION
flood, HPACK bomb, control-frame floods) inside Mica's protocol core
(`Mica::HTTP2`, from the Mica shard Amber depends on). A connection reaches its
`max_streams_per_connection` with a graceful GOAWAY, and clients open a
new one.

#### Request slots (`server.request_slots`)

Every HTTP/1.1 request gets a fresh response object, retired when the request
ends, so a handler (or a fiber it started) that keeps a response can neither
write into the next request's response nor read its headers. With
`request_slots.enabled`, the response buffers also come from a pool mapped
once per server process, outside the collector's heap: a response holds a
slot only while it is being written, and an idle keep-alive connection holds
none. A response that finds the pool empty takes a heap buffer and counts a
slot miss; nothing waits for a slot.

HTTP/2 streams share the same pool: with slots on, every stream gets a fresh
response output that takes a slot at its first write and returns it when the
stream ends, however it ends (finished, reset by the client, failed, or cut
off with its connection). With slots off, streams take pooled outputs, each
bound to one request at a time, so a fiber of a finished request that wakes
late can never write into the stream that holds the output next.

```yaml
server:
  request_slots:
    enabled: false            # off by default for now
    count: 4096               # unset: max_connections + 1,024, at most 16,384 (2,048 with no limit)
    buffer_bytesize: 32768    # 4,096 to 1,048,576, rounded up to whole pages
    trim_interval_seconds: 10 # above 0, at most 86,400; slots no request took since the last trim give their pages back
    poison_on_release: false  # specs only: fill each returned slot with a marker; turns trimming off
```

The server logs the slot count, the buffer size and the address space it
reserved at start. Amber requires Crystal 1.22 or later, below 2.0.

Amber strips leading and trailing spaces and tabs from HTTP field values
before dispatch. When an action reads a body sent with `Expect: 100-continue`, HTTP/1.1
sends an interim 100 Continue before the final response. HTTP/1.0 ignores
that expectation and sends only the final response.

The calls on one response output (`write`, `flush`, `close`) run one at a
time, so several fibers may write the same response; each call's bytes stay
together. A fiber the handler started that is still writing when its request
ends does not hold the request up: the response is retired at once, the
fiber's write raises `IO::Error`, and the connection is closed instead of
serving another request.

On `Amber::Server::BuildHTTPServer` and `Amber::Server#start`, whenever any
HTTP/1.1 connection timeout is set, which is the default because
`server.keep_alive_timeout_seconds` defaults to 150, `request.body` in an
HTTP/1.1 handler is wrapped by `Amber::Server::RequestBodyWithDeadline`; on
Crystal 1.22 and later, with request slots on or off, that wrapper in turn holds
an `Amber::Server::RetirableRequestBody`, which wraps the body stdlib built and
refuses reads once the request has ended. Code that branches on the body's type
such as `is_a?(HTTP::FixedLengthContent)` should unwrap both layers in order:

```crystal
body = context.request.body
body = body.body if body.is_a?(Amber::Server::RequestBodyWithDeadline)
body = body.wrapped_body if body.is_a?(Amber::Server::RetirableRequestBody)
if body.is_a?(HTTP::FixedLengthContent)
  # ...
end
```

### SessionConfig

```yaml
session:
  key: "amber.session"         # Cookie name (default: "amber.session")
  store: "signed_cookie"       # Store type (default: "signed_cookie")
  expires: 3600                # Cookie lifetime and adapter idle TTL in seconds (default: 0 = session cookie)
  max_age_seconds: 1209600     # Longest a session lives, from sign-in (default: 1209600, two weeks)
  adapter: "memory"            # Backend adapter for store: adapter (default: "memory")
  max_memory_sessions: 10000   # Most sessions the memory adapter keeps (default: 10000)
```

Valid `store` values: `"signed_cookie"`, `"encrypted_cookie"`, `"adapter"`, `"redis"`

- `signed_cookie` and `encrypted_cookie` keep the whole session in the visitor's
  cookie, so the server holds nothing for it. `encrypted_cookie` also hides the
  contents from the visitor.
- `adapter` keeps the session on the server through `adapter`, and the cookie
  carries only the encrypted session id. `redis` is read the same way.
- The `memory` adapter keeps at most `max_memory_sessions` sessions per process.
  When it is full, starting a new session drops the session used longest ago.
- Every session ends `max_age_seconds` after its first write or after sign-in
  (`regenerate_session!`), whichever store keeps it: an older session is read
  as empty, so a copied cookie stops working then. `expires` and
  `max_age_seconds` take 0 (1 for `max_age_seconds`) to 34,560,000 seconds
  (400 days); the server does not start with a value outside that range.
- A session that started more than 300 seconds ahead of the server's clock is
  read as empty; keep the clocks of servers that share a secret within that.
- `session.destroy` (sign-out) also ends a cookie session for every copy of
  its cookie when the session was signed in with `regenerate_session!`, so
  call it at sign-in: the session id is listed as revoked until the session
  would have expired. Calling `regenerate_session!` on a session that was
  signed in that way already lists its earlier id too. With `adapter: memory`
  the list lives in each process and holds up to `max_memory_sessions` ids;
  when one more finds it full, every cookie session issued up to and including
  that second is refused and those visitors sign in again. The second is read
  from the server's clock when the list overflows, not when the request read
  its session; when the list holds a session with a later issue time, as after
  a clock was corrected backward, it is that time. A later overflow never
  moves it back. When ended sessions left the full list while the clock ran
  ahead and the clock is corrected afterward, every cookie session issued up
  to the latest of those is refused as well. A session that starts
  after the overflow is accepted, the new one of the request that filled the
  list included. It ends `max_age_seconds` after it started, also when the
  clock was corrected backward and has not reached the second of the overflow
  yet. A restart empties that list, so an
  ended cookie reads as signed in again until `max_age_seconds`; a shared
  adapter keeps the list. An app that runs more than one process uses a shared
  adapter for sign-outs to reach every process (the server warns at startup
  otherwise); each entry there also covers the 300 seconds of clock difference
  allowed between servers.
- Signed and encrypted cookies carry their cookie name inside what is signed,
  so a value set under one cookie name is refused under any other. Values
  written by 2.0.0-beta.21 and earlier carry no name and read as missing, so
  sessions from before the upgrade end and their users sign in again.

A request whose flash is empty does not write the session, so a visitor who
never sends a session cookie back is given no session.

### DatabaseConfig

```yaml
database:
  url: "postgres://localhost/my_app_development"
```

### LoggingConfig

```yaml
logging:
  severity: "debug"            # Log level (default: "debug")
  colorize: true               # Color output (default: true)
  color: "light_cyan"          # Log color
```

Amber reads `logging.severity` (or `AMBER_LOGGING_SEVERITY`) but leaves
setting up Crystal's `Log` to the application. The app applies the level
once at boot, after every `require` and before `Amber::Server.start`:

```crystal
# src/my_app.cr
Amber.settings.logging.apply_severity_to_log
Amber::Server.start
```

Every `Log` source then logs at that level, to standard output, in place of
any level set before it. At `debug`, `Amber::Pipe::Logger`
writes its request lines, with control characters in request values as visible
escapes such as `\n`. Apps generated by Amber CLI 2.0.15 and later have
the line; add it to an app generated earlier. To log somewhere else, pass a
backend: `apply_severity_to_log(Log::IOBackend.new(STDERR))`.

### JobsConfig

```yaml
jobs:
  adapter: "memory"            # Queue backend (default: "memory")
  workers: 2                   # Number of worker fibers (default: 1)
  work_stealing: false         # Enable idle-server processing (default: false)
  polling_interval_seconds: 1.0  # Worker poll interval (default: 1.0)
  scheduler_interval_seconds: 5.0  # Scheduler interval (default: 5.0)
  auto_start: false            # Auto-start on server boot (default: false)
  max_retained_jobs: 1000      # Completed, dead and failed jobs (each) the memory adapter keeps (1 to 10000; default: 1000)
```

### MailerConfig

SMTP timeouts use seconds, including fractions from 0.001 through 86400.
Omitted keys use the defaults below. Only the reply to DATA's final dot
uses `data_termination_timeout`. See the [mailer guide](mailer.md#smtpadapter).

```yaml
mailer:
  adapter: "memory"            # Delivery backend (default: "memory")
  default_from: "noreply@example.com"
  smtp:
    host: "smtp.example.com"
    port: 587
    username: "user@example.com"
    password: "secret"
    use_tls: true               # STARTTLS, TLS 1.3 by default
    use_implicit_tls: false     # TLS from the first byte (port 465)
    ca_certificates_file: null  # PEM roots in place of the build's own roots
    helo_domain: "example.com"
    connect_timeout: 30
    read_timeout: 300
    write_timeout: 300
    data_termination_timeout: 600
```

### PubSubConfig

```yaml
pubsub:
  adapter: "memory"            # PubSub backend (default: "memory")
```

### StaticConfig

```yaml
static:
  headers:
    Cache-Control: "public, max-age=3600"
```

`Amber::Pipe::Static` applies these headers to existing static files. A
fingerprinted filename such as
`app-0123456789abcdef0123456789abcdef.css` receives
`Cache-Control: public, max-age=31536000, immutable`; an unfingerprinted file
uses the configured policy, or `no-cache` when no policy is configured. Amber
also returns `X-Content-Type-Options: nosniff` and `Vary: Accept-Encoding`.

A `Cache-Control` that an earlier handler already set on the response takes
precedence over all of these, and Amber leaves it as it is.

An application with its own cache policy, such as a different fingerprint
scheme, subclasses `Amber::Pipe::Static` and overrides
`#cache_control(request_path)`. The hook runs only for a file the pipe
serves, so a path that falls through to a controller keeps the controller's
own policy.

Put build-authored CSS, JavaScript, images, fonts, and downloads under
`app/assets/`, compile them to `public/assets/`, and resolve them through the
asset manifest. Keep user uploads on a separate persistent-storage lifecycle.

### SecurityHeadersConfig

```yaml
security_headers:
  content_type_options: "nosniff"                         # X-Content-Type-Options
  frame_options: "DENY"                                   # X-Frame-Options
  content_security_policy: "frame-ancestors 'none'"       # Content-Security-Policy
  referrer_policy: "strict-origin-when-cross-origin"      # Referrer-Policy
  permissions_policy: ""                                  # Permissions-Policy (off)
  cross_origin_opener_policy: ""                          # Cross-Origin-Opener-Policy (off)
  strict_transport_security: "max-age=63072000"           # HTTPS requests only
```

`Amber::Pipe::SecurityHeaders` sends these headers. The values above are the
defaults, so an application that plugs the pipe and leaves the section out
gets every header whose default is not empty; name only the keys you change.
An empty string turns that one header off. `Amber::Pipe::Static` sends
`X-Content-Type-Options: nosniff` on the files it serves on its own, whatever
this section says, unless `static.headers` sets `X-Content-Type-Options`
itself.

The defaults have two effects a page can notice. `frame_options: "DENY"` and
`frame-ancestors 'none'` stop every site, the application included, from
showing its pages in a frame; set `"SAMEORIGIN"` and `"frame-ancestors
'self'"` for an application that frames its own pages. On HTTPS,
`Strict-Transport-Security` makes browsers use HTTPS for the host for two
years, so serve it over HTTPS before turning HTTPS on in production. A
misspelled key in the section fails the boot, and so does a top-level key
one or two letters from a section name, such as `security_headders`. The
section needs the V2 settings format: a flat V1 file that names it, or an
`AMBER_SECURITY_HEADERS_*` variable set beside one, fails the boot as well,
as does an `AMBER_SECURITY_HEADERS_*` variable that names no setting.

Two headers are off by default because their strict values break ordinary
features; turn them on once you know the application does not use what they
block:

- `permissions_policy` denies browser features. `"accelerometer=(), camera=(),
  geolocation=(), gyroscope=(), magnetometer=(), microphone=(), payment=(),
  usb=()"` suits an application with no camera, location or in-page payment
  (an Apple Pay or Google Pay button needs `payment`).
- `cross_origin_opener_policy: "same-origin"` cuts the link between a page and
  a popup from another site. Leave it off when the application signs users in
  or takes payments through a popup, or is opened as one.

- `strict_transport_security` is sent only when `HTTP::Request#https?` is
  true, the same test the cookie jar uses to send `Secure` cookies: Amber
  terminates TLS itself (both `server.ssl` files are set), or a trusted
  proxy (`server.trusted_proxies`) reports that the client used HTTPS. See
  [Running behind a TLS-terminating proxy](#running-behind-a-tls-terminating-proxy).
- The default `strict_transport_security` pins this host to HTTPS for two
  years and leaves sibling subdomains alone. Once every subdomain of the
  domain is served over HTTPS, add `includeSubDomains`
  (`"max-age=63072000; includeSubDomains"`); a browser that sees it refuses
  plain HTTP on all of them for the whole `max-age`, and the setting cannot
  be withdrawn from browsers that already have it.
- The default `content_security_policy` carries only `frame-ancestors`, so it
  does not restrict scripts, styles, or images. An application with a full
  policy puts it here, keeping a `frame-ancestors` directive in it.
- The pipe never replaces a header that is already on the response: a pipe
  plugged earlier keeps its value, and a controller that assigns one of these
  headers with `response.headers["Name"] = value` has the final word.
  `headers.add` appends a second value instead of replacing the pipe's.
- A value with a line break or another control character that HTTP headers
  refuse raises `Amber::Exceptions::ConfigurationError` when the settings
  load or the value is assigned, so it fails the boot instead of a response.
- Some responses are produced before any pipeline's pipes run. A request
  whose route constraint fails gets the headers of the `SecurityHeaders`
  pipe plugged into that route's pipeline (none when that pipeline plugs
  none). A request that matches no route, and every WebSocket handshake,
  belong to no pipeline, even when an HTTP route also matches the path:
  when the application plugs `SecurityHeaders` into any pipeline, they get
  the application-wide `security_headers` settings. That covers the 101
  that accepts a handshake, the 426 for an unsupported version and the 400
  for a handshake without a `Sec-WebSocket-Key`.

Plug the pipe early in every browser, API and static pipeline, after `Error`
and `Logger` and before `Static`. It writes its headers before the rest of
the pipeline runs, so the error pages `Error` renders for a failing
controller, and the files and 404s the static pipeline serves, carry them
too:

```crystal
pipeline :web do
  plug Amber::Pipe::Error.new
  plug Amber::Pipe::Logger.new
  plug Amber::Pipe::SecurityHeaders.new
  plug Amber::Pipe::Session.new
  plug Amber::Pipe::Flash.new
  plug Amber::Pipe::CSRF.new
end

pipeline :static do
  plug Amber::Pipe::Error.new
  plug Amber::Pipe::SecurityHeaders.new
  plug Amber::Pipe::Static.new("./public")
end
```

### CSRF and trusted origins

The `Amber::Pipe::CSRF` pipe passes GET, HEAD, OPTIONS and TRACE on the
request line without a token. Every other request needs a valid token
in the `_csrf` parameter or, if absent, the `X-CSRF-TOKEN` header. The
pipe checks the browser's origin before reading the token. A failed origin
check returns HTTP 403 (`CSRF check failed.`) and leaves a one-use token
available.

- `Sec-Fetch-Site: same-origin` and `Sec-Fetch-Site: none` proceed to
  token verification. Other values, including `same-site` and `cross-site`,
  require an explicitly trusted `Origin`.
- With no `Sec-Fetch-Site`, the `Origin` must match the request's scheme,
  host and effective port or be trusted. An opaque `null` origin fails.
  Clients that send neither header still need the token.

To accept forms from another origin, list each whole HTTP or HTTPS origin
in the app's V2 environment file. The default list is empty.

```yaml
csrf:
  trusted_origins:
    - "https://editor.example"
    - "https://admin.example:8443"
```

Each entry needs a scheme and host. The port defaults to 80 for HTTP and
443 for HTTPS. For IPv6, use brackets as in `https://[::1]:8443`. Equivalent
spellings of the same IPv6 address match. A zone identifier, path,
trailing slash or wildcard causes a configuration error naming the entry.
These settings are independent of CORS.

Behind a reverse proxy, preserve the public `Host` including any nondefault
port. Amber uses `request.scheme`, which honors the configured header family
for [trusted proxies](#running-behind-a-tls-terminating-proxy), including
UNIX socket peers when `server.unix_socket` is set. A trusted proxy reporting
`X-Forwarded-Proto: https` under the default header family makes
`https://app.example` match `Host: app.example` over an HTTP connection
to Amber.

### WebSocketsConfig

Which pages may open a WebSocket to the application. A handshake is answered 403, before the upgrade, unless its `Origin` is the application's own (the host and port in `Host`) or one listed here. See the WebSockets guide, "Handshake Origin".

```yaml
websockets:
  allowed_origins:
    - "https://admin.example"
  origin_required: false
```

| Property | Type | Default | Description |
|----------|------|---------|-------------|
| `allowed_origins` | `Array(String)` | `[]` | Whole origins, as a browser sends them (lowercase, no default port, no path), allowed besides the application's own; `"*"` allows every origin. An entry that is not an origin fails the boot |
| `origin_required` | `Bool` | `false` | Refuse a handshake with no `Origin`. Browsers always send one, so the default accepts clients that are not browsers |
| `heartbeat_interval_seconds` | `Int32` | `30` | Seconds between heartbeats of a connection, 1 to 30. At each one the server pings the client and closes the connection (code 1008) when its session has ended; with a shared server-side session store this is the longest a connection outlives a sign-out handled by another process. A value outside the range fails the boot |
| `max_channels_per_socket` | `Int32` | `100` | The most channel topics one socket may be joined to at once, 1 to 10,000. A join past it is refused with `{"event":"join_refused","topic":"...","reason":"too_many_channels"}` and the socket stays open. A value outside the range fails the boot |
| `max_subscribers_per_channel` | `Int32` | `10000` | The most sockets one channel topic may hold at once in a server process, 1 to 1,000,000. A join past it is refused with `{"event":"join_refused","topic":"...","reason":"channel_full"}` and the socket stays open. A value outside the range fails the boot |

This section is set in the settings file; it has no environment variable overrides.

## Environment Variable Overrides

### Flat files and missing files

In a flat file, settings such as `host` and `port` go at the top level.
Amber reads the same five HTTPS listener variables as it does with a
nested `server:` section.

| Variable | Fallback with a flat file |
|---|---|
| `AMBER_SERVER_SSL_KEY_FILE` | Use `ssl_key_file` from the file, if present |
| `AMBER_SERVER_SSL_CERT_FILE` | Use `ssl_cert_file` from the file, if present |
| `AMBER_SERVER_SSL_CIPHER_SUITES` | Use the default cipher suites |
| `AMBER_SERVER_SSL_KEY_EXCHANGE_GROUPS` | Use the default key exchange groups |
| `AMBER_SERVER_SSL_SESSION_TICKET_COUNT` | Send one ticket per full handshake |

Each variable overrides only its own setting. Supply both paths to
[serve HTTPS](#serving-https-from-the-app-require-ambertls). A path set to
an empty string replaces the file value and stops startup. To serve plain
HTTP, leave both paths out of the file and unset both path variables.
Use nested `server.ssl` to set the two preference lists or the ticket count
in YAML.

A flat file also reads `AMBER_PARAMS_*` and uses `AMBER_SERVER_SECRET_KEY_BASE`
when its own secret is absent or blank. It rejects `AMBER_SERVER_TRUSTED_PROXIES`,
`AMBER_SERVER_TRUSTED_PROXY_HEADERS`, `AMBER_SERVER_UNIX_SOCKET` and
`AMBER_SECURITY_HEADERS_*`. Other server variables, including
`AMBER_SERVER_HOST` and `AMBER_SERVER_PORT`, leave the flat settings unchanged.

When [the file is missing](#when-the-environment-file-is-missing),
development and test read the five TLS variables and the secret key base
on top of the defaults. Other environments still require a file.

### Nested files

In a file with a `server:` section, the settings in the table below and the scalar fields, nested sections and existing `Hash` keys of a registered custom section can be overridden with an environment variable. The `static` and `secrets` sections take no environment overrides.

The naming convention is `AMBER_{SECTION}_{KEY}`:

| Environment Variable | Config Property |
|---------------------|----------------|
| `AMBER_NAME` | `name` |
| `AMBER_SERVER_HOST` | `server.host` |
| `AMBER_SERVER_PORT` | `server.port` |
| `AMBER_SERVER_PORT_REUSE` | `server.port_reuse` |
| `AMBER_SERVER_PROCESS_COUNT` | `server.process_count` |
| `AMBER_SERVER_SECRET_KEY_BASE` | `server.secret_key_base` |
| `AMBER_SERVER_SSL_KEY_FILE` | `server.ssl.key_file` |
| `AMBER_SERVER_SSL_CERT_FILE` | `server.ssl.cert_file` |
| `AMBER_SERVER_TRUSTED_PROXIES` | `server.trusted_proxies` (comma-separated) |
| `AMBER_SERVER_TRUSTED_PROXY_HEADERS` | `server.trusted_proxy_headers` |
| `AMBER_SERVER_UNIX_SOCKET` | `server.unix_socket` |
| `AMBER_SERVER_GC_INITIAL_HEAP_MIB` | `server.gc_initial_heap_mib` |
| `AMBER_SERVER_TCP_NODELAY` | `server.tcp_nodelay` |
| `AMBER_SERVER_LISTEN_BACKLOG` | `server.listen_backlog` |
| `AMBER_SERVER_MAX_CONNECTIONS` | `server.max_connections` |
| `AMBER_SERVER_KEEP_ALIVE_TIMEOUT_SECONDS` | `server.keep_alive_timeout_seconds` |
| `AMBER_SERVER_KEEP_ALIVE_TIMEOUT_UNDER_PRESSURE_SECONDS` | `server.keep_alive_timeout_under_pressure_seconds` |
| `AMBER_SERVER_REQUEST_HEAD_TIMEOUT_SECONDS` | `server.request_head_timeout_seconds` |
| `AMBER_SERVER_REQUEST_BODY_TIMEOUT_SECONDS` | `server.request_body_timeout_seconds` |
| `AMBER_SERVER_WRITE_TIMEOUT_SECONDS` | `server.write_timeout_seconds` |
| `AMBER_SERVER_GC_FREE_SPACE_DIVISOR` | `server.gc_free_space_divisor` |
| `AMBER_SERVER_GC_MAX_HEAP_MIB` | `server.gc_max_heap_mib` |
| `AMBER_SERVER_GC_INCREMENTAL` | `server.gc_incremental` |
| `AMBER_SERVER_GC_PAUSE_TARGET_MS` | `server.gc_pause_target_ms` |
| `AMBER_SERVER_SSL_CIPHER_SUITES` | `server.ssl.cipher_suites` (comma-separated) |
| `AMBER_SERVER_SSL_KEY_EXCHANGE_GROUPS` | `server.ssl.key_exchange_groups` (comma-separated) |
| `AMBER_SERVER_SSL_SESSION_TICKET_COUNT` | `server.ssl.session_ticket_count` |
| `AMBER_SERVER_HTTP2_ENABLED` | `server.http2.enabled` |
| `AMBER_SERVER_HTTP2_H2C` | `server.http2.h2c` |
| `AMBER_SERVER_HTTP2_EXTENDED_CONNECT` | `server.http2.extended_connect` |
| `AMBER_SERVER_HTTP2_LIMITS` | `server.http2.limits` |
| `AMBER_SERVER_HTTP2_MAX_CONCURRENT_STREAMS` | `server.http2.max_concurrent_streams` |
| `AMBER_SERVER_HTTP2_INITIAL_WINDOW_SIZE` | `server.http2.initial_window_size` |
| `AMBER_SERVER_HTTP2_CONNECTION_WINDOW_SIZE` | `server.http2.connection_window_size` |
| `AMBER_SERVER_HTTP2_HEADER_TABLE_SIZE` | `server.http2.header_table_size` |
| `AMBER_SERVER_HTTP2_MAX_HEADER_LIST_BYTES` | `server.http2.max_header_list_bytes` |
| `AMBER_SERVER_HTTP2_MAX_STREAMS_PER_CONNECTION` | `server.http2.max_streams_per_connection` |
| `AMBER_SERVER_HTTP2_PREFACE_TIMEOUT_SECONDS` | `server.http2.preface_timeout_seconds` |
| `AMBER_SERVER_HTTP2_HEADER_TIMEOUT_SECONDS` | `server.http2.header_timeout_seconds` |
| `AMBER_SERVER_HTTP2_IDLE_TIMEOUT_SECONDS` | `server.http2.idle_timeout_seconds` |
| `AMBER_SERVER_HTTP2_PING_TIMEOUT_SECONDS` | `server.http2.ping_timeout_seconds` |
| `AMBER_SERVER_HTTP2_DRAIN_TIMEOUT_SECONDS` | `server.http2.drain_timeout_seconds` |
| `AMBER_SERVER_REQUEST_SLOTS_ENABLED` | `server.request_slots.enabled` |
| `AMBER_SERVER_REQUEST_SLOTS_COUNT` | `server.request_slots.count` |
| `AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE` | `server.request_slots.buffer_bytesize` |
| `AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS` | `server.request_slots.trim_interval_seconds` |
| `AMBER_SERVER_REQUEST_SLOTS_POISON_ON_RELEASE` | `server.request_slots.poison_on_release` |
| `AMBER_DATABASE_URL` or `DATABASE_URL` | `database.url` |
| `AMBER_SESSION_KEY` | `session.key` |
| `AMBER_SESSION_STORE` | `session.store` |
| `AMBER_SESSION_EXPIRES` | `session.expires` |
| `AMBER_SESSION_ADAPTER` | `session.adapter` |
| `AMBER_SESSION_MAX_MEMORY_SESSIONS` | `session.max_memory_sessions` |
| `AMBER_SESSION_MAX_AGE_SECONDS` | `session.max_age_seconds` |
| `AMBER_PUBSUB_ADAPTER` | `pubsub.adapter` |
| `AMBER_LOGGING_SEVERITY` | `logging.severity` |
| `AMBER_LOGGING_COLORIZE` | `logging.colorize` |
| `AMBER_LOGGING_COLOR` | `logging.color` |
| `AMBER_JOBS_ADAPTER` | `jobs.adapter` |
| `AMBER_JOBS_WORKERS` | `jobs.workers` |
| `AMBER_JOBS_WORK_STEALING` | `jobs.work_stealing` |
| `AMBER_JOBS_POLLING_INTERVAL_SECONDS` | `jobs.polling_interval_seconds` |
| `AMBER_JOBS_SCHEDULER_INTERVAL_SECONDS` | `jobs.scheduler_interval_seconds` |
| `AMBER_JOBS_AUTO_START` | `jobs.auto_start` |
| `AMBER_JOBS_MAX_RETAINED_JOBS` | `jobs.max_retained_jobs` |
| `AMBER_MAILER_ADAPTER` | `mailer.adapter` |
| `AMBER_MAILER_DEFAULT_FROM` | `mailer.default_from` |
| `AMBER_MAILER_SMTP_HOST` | `mailer.smtp.host` |
| `AMBER_MAILER_SMTP_PORT` | `mailer.smtp.port` |
| `AMBER_MAILER_SMTP_USERNAME` | `mailer.smtp.username` |
| `AMBER_MAILER_SMTP_PASSWORD` | `mailer.smtp.password` |
| `AMBER_MAILER_SMTP_USE_TLS` | `mailer.smtp.use_tls` |
| `AMBER_MAILER_SMTP_USE_IMPLICIT_TLS` | `mailer.smtp.use_implicit_tls` |
| `AMBER_MAILER_SMTP_CA_CERTIFICATES_FILE` | `mailer.smtp.ca_certificates_file` |
| `AMBER_MAILER_SMTP_HELO_DOMAIN` | `mailer.smtp.helo_domain` |
| `AMBER_MAILER_SMTP_CONNECT_TIMEOUT` | `mailer.smtp.connect_timeout` |
| `AMBER_MAILER_SMTP_READ_TIMEOUT` | `mailer.smtp.read_timeout` |
| `AMBER_MAILER_SMTP_WRITE_TIMEOUT` | `mailer.smtp.write_timeout` |
| `AMBER_MAILER_SMTP_DATA_TERMINATION_TIMEOUT` | `mailer.smtp.data_termination_timeout` |
| `AMBER_SECURITY_HEADERS_CONTENT_TYPE_OPTIONS` | `security_headers.content_type_options` |
| `AMBER_SECURITY_HEADERS_FRAME_OPTIONS` | `security_headers.frame_options` |
| `AMBER_SECURITY_HEADERS_CONTENT_SECURITY_POLICY` | `security_headers.content_security_policy` |
| `AMBER_SECURITY_HEADERS_REFERRER_POLICY` | `security_headers.referrer_policy` |
| `AMBER_SECURITY_HEADERS_PERMISSIONS_POLICY` | `security_headers.permissions_policy` |
| `AMBER_SECURITY_HEADERS_CROSS_ORIGIN_OPENER_POLICY` | `security_headers.cross_origin_opener_policy` |
| `AMBER_SECURITY_HEADERS_STRICT_TRANSPORT_SECURITY` | `security_headers.strict_transport_security` |

A `security_headers` variable set to an empty string turns that header off.

Boolean environment variables accept `"true"`, `"1"`, `"yes"` (case-insensitive) as true. All other values are treated as false.

## Custom Configuration Sections

Register custom configuration types to add application-specific settings that load from YAML and support environment variable overrides.

### Defining a Custom Config

```crystal
struct StripeConfig
  include YAML::Serializable

  property api_key : String = ""
  property webhook_secret : String = ""
  property currency : String = "usd"

  def initialize
  end
end

# Register with Amber's configuration system
Amber::Configuration.register(:stripe, StripeConfig)
```

### YAML Configuration

Add your custom section to the environment YAML file:

```yaml
name: "my_app"

server:
  port: 3000

stripe:
  api_key: "sk_test_..."
  webhook_secret: "whsec_..."
  currency: "usd"
```

### Accessing Custom Config

```crystal
stripe = Amber.settings.custom(:stripe, StripeConfig)
stripe.api_key          # => "sk_test_..."
stripe.webhook_secret   # => "whsec_..."
stripe.currency         # => "usd"
```

### Overriding Custom Config from the Environment

Registered custom sections take `AMBER_{SECTION}_{KEY}` overrides exactly like the built-in sections. Section and key names are upper-cased, and any character other than a letter or digit becomes `_`. Nested mappings extend the name: `AMBER_{SECTION}_{SUBSECTION}_{KEY}`.

```bash
AMBER_STRIPE_API_KEY=sk_live_...     # stripe.api_key
AMBER_STRIPE_CURRENCY=eur            # stripe.currency
```

Values follow the field's type, as in the built-in pass: a `String` field keeps the text as given (an empty value stays empty), a `Bool` field accepts `true`, `1` or `yes`, a `Float` field accepts any number, and other fields read the value as a plain YAML scalar, so `8080` fills an `Int32`. A nested section that is nil or absent is created when one of its variables is set. A section type nested inside itself takes variables at its first level only. A `Hash` field takes a variable for each key it already has (`AMBER_{SECTION}_{FIELD}_{KEY}`), converted like a field of the Hash's value type; the environment cannot add keys to it. When the file has no such section and the registered default cannot be written as YAML, its `Hash` keys take no variables. Any other field takes its variable whatever the YAML holds there, so a malformed value in the file is replaced, not kept. The section is rebuilt from the YAML it was loaded from, so fields the type does not serialize keep their loaded values. When the file has no such section, it is rebuilt from the registered default: every field whose value is a `String`, `Bool`, integer, float, `Time`, enum, an `Array` or `Hash` of the first four, or a nested section, and every field whose converter defines its own `to_yaml`, keeps the default's value; any other field takes its declared default. A value that does not fit the field's type raises `Amber::Exceptions::ConfigurationError` naming the variable; the value itself is left out of the message.

## The Application Secret

Amber signs and encrypts cookies with `settings.secret_key_base`. Make one with `openssl rand -hex 32` and give every process and host of the app the same value. The highest of these wins, and a blank variable or file value counts as not set:

1. A value assigned in code after the settings load, such as a credential: `Amber.settings.secret_key_base = credentials.secret_key_base`
2. `AMBER_SERVER_SECRET_KEY_BASE`
3. `server.secret_key_base` in the settings file

In a flat (V1) settings file, the file's `secret_key_base` wins over the variable. Assigning a blank value with `settings.secret_key_base =` clears the secret, so check that a credential is present before you assign it.

In production the server does not start without a secret, and `Amber::Server::BuildHTTPServer` refuses to build one for a program that binds its own listeners. In every other environment each process makes a random one and logs a warning: sessions end when the process stops.

Assigning `settings.app_config = config` with no secret in `config` keeps the secret configured before. The host, port, process count and TLS files come from `config`.

To change the secret and keep visitors signed in, put the old one in `settings.previous_secrets`. The secret and every entry of `previous_secrets` must be at least 32 bytes; the server does not start with a shorter one, and names the setting. `AMBER_ENCRYPTION_KEY` (or `.encryption_key`) must be at least 32 bytes too.

## Credentials Directory

`Amber::Configuration::CredentialsDirectory` reads a directory with one file per credential, where the file name is the credential name and the file contents are its value. This is the layout systemd's `LoadCredential=` and `LoadCredentialEncrypted=` produce in `$CREDENTIALS_DIRECTORY`. `Amber::Configuration.register_credentials` reads that directory into a typed, registered section.

### Registering a Credentials Section

Declare the section as a `YAML::Serializable` struct whose fields are `String` or `String?`, one per credential file:

```crystal
# config/credentials.cr
struct AppCredentials
  include YAML::Serializable

  property secret_key_base : String = ""
  property database_url : String? = nil

  def initialize
  end
end

# ENV is read here, once, at the application boundary. Amber's reader takes
# the directory as an argument and never reads ENV itself.
if credentials_directory = ENV["CREDENTIALS_DIRECTORY"]?
  Amber::Configuration.register_credentials(:credentials, AppCredentials, credentials_directory)
else
  Amber::Configuration.register(:credentials, AppCredentials)
end
```

Read it like any custom section:

```crystal
credentials = Amber.settings.custom(:credentials, AppCredentials)
credentials.secret_key_base
```

### Require Order in Generated Apps

`Amber.settings` loads once, on its first read, and only sections registered by then are part of it. Generated apps read settings early (`config/database.cr` reads `Amber.settings.database_url`), so `config/application.cr` requires the credentials registration right after Amber and before anything that reads settings:

```crystal
# config/application.cr
require "amber"
require "./credentials"   # registers the credentials section
require "./database"      # first Amber.settings read
require "./initializers/**"
# ...
```

`register_credentials` raises `Amber::Exceptions::CredentialsRegisteredAfterSettingsLoad` when settings are already loaded, so a misordered require fails at boot rather than leaving the section silently missing.

### Rules the Reader Enforces

Each failure to read raises a named subclass of `Amber::Exceptions::CredentialsError`; a size cap outside the allowed range raises `ArgumentError` when the reader is built. Messages name the directory and the credential, never its value, and the reader does not log. When the files cannot build the section type, the error from YAML or from the type's own converter or `after_initialize` is dropped, not chained, because it can quote a value.

| Condition | Error |
|-----------|-------|
| Directory missing, or the path is not a directory | `CredentialsDirectoryNotFound` |
| Directory cannot be opened or listed | `CredentialsDirectoryUnreadable` |
| Running on Windows, which has no credentials directory | `CredentialsDirectoryUnsupported` |
| Name is empty, `.`, `..`, longer than 255 bytes, or contains `/` or NUL (`read_credential`, or a key the section type declares) | `CredentialPathTraversal` |
| No file for a requested name, or a dangling symlink | `CredentialNotFound` |
| Symlink whose target is not a file directly inside the directory, a link to another link, or an entry that becomes a symlink before it is opened | `CredentialSymlinkOutsideDirectory` |
| Entry is a subdirectory, FIFO, socket, or device | `CredentialNotARegularFile` |
| File the process may not read | `CredentialUnreadable` |
| File larger than the size cap (64 KiB by default) | `CredentialTooLarge` |
| Names and contents of one read, a single `read_credential` included, larger than the total cap (1 MiB by default) | `CredentialsDirectoryTooLarge` |
| Files cannot build the section type | `CredentialsDoNotFitSection` |

Each read opens the directory once and then lists, checks and opens every entry relative to that open directory (`openat`), so replacing the directory or one of its parents with a symlink part way through cannot redirect the read. A symlink is followed one step, and only when its target is a file directly inside the directory; that file is then opened by name through the open directory. Each file is opened without following a final symlink and without waiting on a FIFO, and its type and size are checked on the open file, so an entry swapped for a symlink, a FIFO or another special file after it was listed is rejected rather than read. A file is read no further than the smaller of the per-file cap and what the total cap still leaves. Pass different caps by name: `register_credentials(:credentials, AppCredentials, directory, maximum_file_size: 128_i64 * 1024, maximum_total_size: 2_i64 * 1024 * 1024)`.

File contents are kept byte for byte, including a trailing newline, so write credential files without one (`printf '%s' "$secret" > secret_key_base`). Only the files the section declares are read: other files in the directory are neither read nor checked, and fields with no file keep their default.

### Credentials and the Other Layers

- `AMBER_{SECTION}_{KEY}` variables override individual credentials, as for every other section.
- A credentials section must not also appear in the environment YAML file. The loader raises `Amber::Exceptions::ConfigurationError` when it finds one, because the YAML copy would otherwise replace the directory values.

## Configuration Validation

All configuration sections include built-in validation. Call `validate!` to check all settings at startup:

```crystal
config = Amber::Configuration::AppConfig.from_yaml(File.read("config/environments/production.yml"))
config.validate!(Amber::Environment::Env.new("production"))
# Raises Amber::Exceptions::ConfigurationError if any validation fails
```

Validation checks include:
- Port range (1-65535)
- Process count (>= 1)
- Secret key base required in production
- Secret key base minimum length (32 characters)
- SSL file existence when SSL is enabled
- Valid session store type
- Valid logging severity level

## Configuration Priority

For a nested settings file, Amber resolves configuration values in this
order, highest priority first. [Flat files](#flat-files-and-missing-files)
use the same priority for TLS and have their own rules for other settings.

1. **Environment variables** (`AMBER_SERVER_PORT=8080`, `AMBER_STRIPE_API_KEY=...`)
2. **Environment YAML file** (`config/environments/production.yml`), or the **credentials directory** for a section registered with `register_credentials`
3. **Compiled defaults** (hardcoded in the config classes)

## Full Example

A complete `config/environments/production.yml`:

```yaml
name: "my_app"

server:
  host: "0.0.0.0"
  port: 3000
  port_reuse: true
  process_count: 4
  secret_key_base: "" # set AMBER_SERVER_SECRET_KEY_BASE
  ssl:
    key_file: "/etc/ssl/private/app.key"
    cert_file: "/etc/ssl/certs/app.crt"

database:
  url: "postgres://user:pass@db-host/my_app_production"

session:
  key: "my_app.session"
  store: "encrypted_cookie"
  adapter: "memory"
  expires: 86400

pubsub:
  adapter: "memory"

logging:
  severity: "info"
  colorize: false

jobs:
  adapter: "memory"
  workers: 4
  auto_start: true
  polling_interval_seconds: 0.5
  work_stealing: true

mailer:
  adapter: "smtp"
  default_from: "noreply@myapp.com"
  smtp:
    host: "smtp.sendgrid.net"
    port: 587
    username: "apikey"
    password: "SG.xxxxx"
    use_tls: true
    helo_domain: "myapp.com"

security_headers:
  content_security_policy: "default-src 'self'; frame-ancestors 'none'"

secrets:
  api_key: "secret_api_key_here"
```

## Source Files

- `src/amber/configuration.cr` -- Requires all configuration files
- `src/amber/configuration/app_config.cr` -- Top-level AppConfig with validation
- `src/amber/configuration/server_config.cr` -- ServerConfig and SSLConfig
- `src/amber/configuration/database_config.cr` -- DatabaseConfig
- `src/amber/configuration/session_config.cr` -- SessionConfig
- `src/amber/configuration/pubsub_config.cr` -- PubSubConfig
- `src/amber/configuration/logging_config.cr` -- LoggingConfig
- `src/amber/configuration/jobs_config.cr` -- JobsConfig
- `src/amber/configuration/mailer_config.cr` -- MailerConfig
- `src/amber/configuration/static_config.cr` -- StaticConfig
- `src/amber/configuration/security_headers_config.cr` -- SecurityHeadersConfig
- `src/amber/configuration/env_override.cr` -- Environment variable override logic
- `src/amber/configuration/custom_registry.cr` -- Custom config registration
- `src/amber/configuration/credentials_directory.cr` -- Credentials directory reader
- `src/amber/exceptions/credentials_error.cr` -- Named credentials errors
- `src/amber/environment.cr` -- Configuration directory (`Amber.path`, `AMBER_ROOT`) and the missing-file rule
- `src/amber/exceptions/configuration_error.cr` -- `ConfigurationError`, `EnvironmentFileMissing`, `AmberRootNotReadable`
- `src/amber/support/file_encryptor.cr` -- Encryption key lookup (`AMBER_ENCRYPTION_KEY`, `$AMBER_ROOT/.encryption_key`, `./.encryption_key`)
