# AC3: the P0 reply's headers, and the trimmed health check

PLAN section 7 (AC3) asks for the default response headers trimmed to what browsers and our own
clients need, each removal justified. This file lists every header field the P0 reply carries on
T2 (HTTP/2 over TLS 1.3) from the workload server, `benchmarks/schema_contract_http_server.cr`,
and what `--trim-response-headers` removes.

Source of the lists: `http2_probe.txt` (`nghttp -nv`, once per server variant and pair) in the
smoke session's T2 and T2c P0 cells, and the same reply read with curl on m4-mini-02 before the
session.

## The P0 reply as AC1 measured it (`T2-...-P0-...` cells without `trim`)

| Field | Value | Where it comes from |
|---|---|---|
| `:status` | `200` | the route handler |
| `content-type` | `text/plain` | the filler route's handler sets it for its body |
| `content-length` | `6` | the standard library's response adds it on close (the body `unused`) |

The benchmark's pipeline plugs no pipes, so nothing else is added: no `date`, `server`,
`x-powered-by`, security headers or cookies. Amber's HTTP/2 layer drops hop-by-hop fields
(`connection`, `keep-alive`, `transfer-encoding` and the like) itself.

## Trimmed (`--trim-response-headers`, cells named `...-trim`)

| Field | Kept or removed | Reason |
|---|---|---|
| `:status 200` | kept | the health check's whole answer |
| body `unused` (6 bytes) | removed | PLAN section 3 defines P0 as an empty-body 200; a health check needs only the status |
| `content-type: text/plain` | removed | with no body there is nothing to type; browsers and our clients read only the status |
| `content-length: 0` | kept, added by the standard library | on HTTP/2 the HEADERS frame's END_STREAM flag already says the body is empty, so it carries no information; removing it needs a change in Amber's HTTP/2 layer, proposed below |

By RFC 7541's encoding, `content-length: 0` costs four bytes as a literal with an indexed name
(the HPACK0 cells), and one byte per reply once an encoder has put it in a 4,096-byte dynamic
table; the smallest-reply cells measure which of the two Amber's encoder sends.

## Amber's defaults: unchanged here, one proposal for a follow-up

- **Proposed default (follow-up, not changed in AC3):** when an HTTP/2 response ends on its
  HEADERS frame (an empty body), Amber's HTTP/2 layer (`Amber::HTTP2::Stream#stage_response_headers`)
  omits the `content-length: 0` the standard library adds. RFC 9113 section 8.1.1 makes
  `content-length` optional on HTTP/2, and END_STREAM on the HEADERS frame states the length.
  It is a library change that needs its own specs and review, so the benchmark keeps it.
- **Not proposed:** dropping `content-type` from Amber's defaults. The trim removes it only
  because the trimmed reply has no body; any reply with a body needs it (browsers sniff an
  untyped body, which `X-Content-Type-Options: nosniff` exists to stop).
- **Noted for a follow-up:** neither the HTTP/1.1 nor the HTTP/2 reply carries `Date`, which
  RFC 9110 section 6.6.1 asks an origin server with a clock to send on 2xx responses. Adding it
  costs bytes on every reply (one indexed byte per reply on HTTP/2 after the first, while the
  value repeats within a second); that trade is for the Amber defaults card (AC6), not this one.
- Generated Amber apps plug pipes the benchmark leaves out (security headers among them); their
  headers are measured with the app as generated in AC6.
