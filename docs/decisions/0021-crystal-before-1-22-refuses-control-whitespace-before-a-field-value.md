# 0021. On Crystal before 1.22.0, Amber brings over Crystal 1.22.3's field-line parser, so VT, FF or CR before a field value is refused

Date: 2026-12-15. Pull request: (this change). Issue: #2006.

## What was chosen
On Crystal before 1.22.0, `src/amber/server/field_value_leading_whitespace.cr` replaces `HTTP.parse_header` with Crystal 1.22.3's own, which skips only SP and HTAB before a field value. A VT, FF or CR after the colon (with or without SP and HTAB before it) stays in the value, stdlib's `HTTP::Headers#add?` refuses it, and `HTTP::Request.from_io` returns 400: stdlib's processor answers `400 Bad Request` and closes the connection, with connection deadlines on or off. The supported floor stays at Crystal 1.20.0 (`shard.yml`).

## Why
RFC 9110 section 5.5 allows only SP and HTAB around a field value. Crystal 1.20 and 1.21 skip every ASCII whitespace byte there, so `Host:\vexample.com` was served as `example.com` and `Content-Length: \r1` as 1, while Crystal 1.22 and later refuse both (1.22.3 in stdlib, 1.22.0 to 1.22.2 through `RequestHeadIO#refused_line`, #1883). One request got two answers depending on the compiler. Every field line of a request head goes through `HTTP.parse_header` on those versions, on the peek path and the `gets` fallback alike, so one method covers every place the head is read, as `src/amber/server/chunked_content_trailer.cr` already does for the chunked reader.

## Evidence
`spec/amber/server/field_value_whitespace_spec.cr` runs on every compiler through the processor `Amber::HTTP2::DualProtocolServer` picks, with deadlines on and off. On Crystal 1.20.0 against the parent commit's `src/`, the VT, FF and CR examples answer 200 (the field is served without the byte); with this change they answer 400 and the next request on the input is not served. On Crystal 1.22.1 and crystal-alpha they pass before and after the change (pull request Testing section).

## Rejected
- Raising the supported floor to Crystal 1.22.0: it drops two released compiler lines that `shard.yml` still promises, for a fix that fits in one method.
- A per-connection reader in front of stdlib's processor (as `RequestHeadIO` does on 1.22): stdlib's processor before 1.22 reads the head and the body through the same IO and has no hook between them, so the reader would need a handler wrapper on every connection to tell head bytes from body bytes; the parser method is reached only for head lines.

## What would change it
Raising the supported floor to Crystal 1.22.0 or later (then this file and its version check go), or a Crystal release before 1.22 that changes `HTTP.parse_header`'s signature or callers. The same replacement also reaches stdlib's `HTTP::Client` and `MIME::Multipart::Parser` on those versions, which then refuse a field led by VT, FF or CR as Crystal 1.22.3 does; a report that an application relies on the old leniency would reopen it.
