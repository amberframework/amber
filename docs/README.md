# Amber V2 Documentation

## Getting Started

- Mac and Linux — [Install the tools](release-candidate-1/install.md) and [build a first app](release-candidate-1/first-app.md).
- [Upgrade a beta app](release-candidate-1/upgrade.md) or [add Amber to an existing Crystal app](getting-started.md#manual-framework-installation).
- [Windows support and archive layout](beta-installation.md)
- [Known issues](release-candidate-1/known-issues.md) and [how to report a fault](release-candidate-1/testing.md#report-one-fault)

## Guides

- [HTTP/1.1 Server](guides/http1.md) -- Starting an HTTP/1.1 server, request limits, timeouts, keep-alive settings, and framing refusals
- [HTTPS from your app](guides/https.md) -- The two files, their settings and environment variables, a check of each step, and every message at start
- [HTTP/2 Server](guides/http2.md) -- HTTP/2 over TLS (ALPN) and h2c behind a proxy, limit presets and abuse limits, app differences, and h2spec conformance
- [Cookies and Sessions](guides/cookies-and-sessions.md) -- Reading and setting cookies, signed and encrypted stores, RFC 6265 permanent store encoding, `__Host-`/`__Secure-` prefixes, and session configuration and stores
- [Security](guides/security.md) -- Security headers and HSTS, CORS preflights and credentials, CSRF tokens and trusted origins
- [Routing](guides/routing.md) -- Route definitions, HTTP methods, resources, namespaces, pipelines, constraints, API versioning, named routes, and WebSocket routes
- [Configuration](guides/configuration.md) -- Typed configuration system, environment YAML files, environment variable overrides, custom config sections, and validation
- [Schema API](guides/schema-api.md) -- Type-safe parameter handling with field declarations, type coercion, validation, custom validators, nested schemas, and content-type parsers
- [File Uploads](guides/uploads.md) -- Multipart form uploads, size limits and `_method` routing, RFC 6266/7578 filenames, streaming to disk, and moving tempfiles to application storage
- [Action Helpers](guides/action-helpers.md) -- Form helpers, URL helpers, asset tags, tag helpers, text formatting, and number formatting
- [WebSockets](guides/websockets.md) -- Channel-based real-time communication, client sockets, message protocol, decoders, presence tracking, connection recovery, RFC 8441 (WebSockets over HTTP/2), and error handling
- [HTTP/2 Client](guides/http2-client.md) -- `Amber::HTTP2::Client` requests, connection reuse, streaming, timeouts, abandonment, and error handling
- [Background Jobs](guides/background-jobs.md) -- Job definition, enqueueing, delayed and scheduled jobs, retries, dead-letter queue, workers, work stealing, and queue adapters
- [Mailer](guides/mailer.md) -- Email composition with fluent API, attachments, SMTP delivery, memory adapter for testing, and custom delivery adapters
- [Testing](guides/testing.md) -- Request helpers, test responses, assertions, controller testing, context builder, and WebSocket testing
- [Performance](guides/performance.md) -- The fastest, smallest app from the start: Mica-compatible and static regexes, the regex-on-mica check, -Dwithout_zlib and -Dwithout_openssl, the starting heap, collector blocks, release units, view caching, and measuring peak RSS and footprint with scripts/probe_app.rb
- [Markdown](guides/markdown.md) -- Markdown to HTML rendering, GFM extensions, table of contents, footnotes, syntax highlighting, and safe mode

## Migration

- [Migration Guide](migration-guide.md) -- Migrating from Amber V1 to V2, covering all breaking changes with before/after code examples
