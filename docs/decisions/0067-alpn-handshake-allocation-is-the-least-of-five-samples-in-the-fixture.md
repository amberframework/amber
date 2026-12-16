# 0067. An ALPN handshake's allocation is the least of five in-process samples, held to the highest reading plus 40 percent

Date: 2026-12-16. Pull request: #2243. Issues: #1949, #1946.

## What was chosen
`spec/fixtures/http2/tls_http2_app.cr` measures the accepted ALPN handshake (client offers `http/1.1, h2`, server picks `h2`) and the refused one (client offers `h3`, server sends alert 120) with `GC.stats.total_bytes`.

- **Counter:** `GC.stats.total_bytes`, the bytes the collector handed out in the fixture process. The client and the server both run in that process, so one reading covers both sides of the handshake.
- **What one sample covers:** connecting, the handshake on both sides, closing, and a 20 ms pause in which the server's fiber finishes with the connection.
- **Isolation:** the samples run before any other listener of the fixture starts, after the earlier HTTP/2 client has closed and the server has dropped its connection (`http2_connection_count == 0`, waited for up to 5 s; the fixture prints the count as `handshake_connections_at_start` and the spec requires `0`, so a sample taken with that connection still open fails). The fixture runs on one thread. Each handshake is sampled `HANDSHAKE_SAMPLES` (5) times and the least sample is reported as `reversed_handshake_bytes` / `unsupported_handshake_bytes`, with every sample in `*_handshake_samples` for a failure report.
- **Ceilings** (`TLSHTTP2AppProbe` in `spec/amber/http2/tls_http2_spec.cr`): the highest reading measured plus 40 percent, rounded up to a KiB: accepted 307,200 bytes (300 KiB), refused 82,944 bytes (81 KiB). A reading equal to the ceiling passes; one byte more fails with `<key>=<bytes> is over its ceiling of <ceiling> bytes`; a missing reading fails with `<key> is missing: the fixture printed no measurement`.

## Why
The counter covers the whole process, and the issue's warning holds: other fibers allocate during a sample. In this fixture the only other fiber with work is the server handling the same connection, which belongs in the measurement. Noise from the collector and stray fibers only adds bytes, so the least of five samples is the handshake's own cost, the method `AllocationHelper#bytes_allocated_per_call` uses (decision 0061).

The readings move more than the 8 percent decision 0004 saw for request paths over 1 KiB: across 20 runs the least sample moved from 193,952 to 218,704 bytes (13 percent) for the accepted handshake and from 43,184 to 58,832 bytes (36 percent) for the refused one, because a handshake is a few large allocations whose count of collector refills varies. 40 percent, the top of decision 0004's range, keeps the refused ceiling above that spread and still fails a handshake that allocates about half again as much. The old 4 MiB ceiling (#1936's draft) was about 19 and 71 times the readings and would have caught nothing short of a runaway.

## Evidence
`spec/fixtures/http2/tls_http2_app.cr` built and run 10 times each with crystal-alpha 1.22.3-incremental-9 and Crystal 1.22.1 (unverified: ran on m4-mini-02, macOS arm64, 2026-12-16): accepted 193,952 to 218,704 bytes, refused 43,184 to 58,832 bytes, every run `reversed_alpn=h2` and `unsupported_alert=120`. Unverified on Linux until CI runs it. The spec's control example sets each ceiling one byte under its reading and asserts the exact failure, for both handshakes, in every run.

## Rejected
- A per-fiber or per-thread counter: Crystal's collector exposes none, and the server's work on the connection must be counted.
- Measuring in the spec process instead of the fixture: the spec process runs the whole suite's fibers; the fixture has nothing else connected while it samples.
- One sample: samples within one run differed by up to 47 percent (refused, alpha run 8: 47,552 to 70,016).
- A ceiling at 25 percent: the refused handshake's own spread (36 percent) would fail an unchanged tree.

## What would change it
A CI platform whose readings come within 10 percent of a ceiling on an unchanged tree (re-measure there and widen), a Beryl release that changes the handshake's buffers, or a collector API that counts one fiber's allocations.
