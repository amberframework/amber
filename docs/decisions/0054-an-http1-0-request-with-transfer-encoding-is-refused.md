# 0054. An HTTP/1.0 request with Transfer-Encoding is refused with 400 on every Crystal version

Date: 2026-12-15. Pull request: #2131. Issue: #2117.

## What was chosen
An HTTP/1.0 request whose head carries a Transfer-Encoding field, any value and the name in any letter case, is answered `400 Bad Request` with `Connection: close`; the handler is not called, its body is not read, and the next request on the connection is never read. This holds with or without a Content-Length beside it. From Crystal 1.22 `Amber::Server::RequestHeadIO` notes the HTTP/1.0 request line and the field line while Crystal parses the head and answers 400 for the head (so `gzip` gets 400, not Crystal's 501). Before Crystal 1.22, `HTTP::Request#misread_framing_refusal` answers the same 400 before routing, through the paths that already refuse misread framing there.

## Why
RFC 9112 section 6.1: "A server or client that receives an HTTP/1.0 message containing a Transfer-Encoding header field MUST treat the message as if the framing is faulty, even if a Content-Length is present, and close the connection after processing the message." An HTTP/1.0 intermediary may not know the field and frame the same bytes differently, so decoding the body risks a desync between it and Amber. Crystal's parser frames by the value alone, whatever the version (stdlib `src/http/common.cr:40-49`), so Amber has to refuse.

Both Crystal lines are covered because Amber already has a pre-dispatch refusal on each: the request loop's head check from 1.22, and `misread_framing_refusal` (called by `Amber::Pipe::Pipeline` and `RequestProcessorWithDeadlines`) before 1.22. CI runs Crystal 1.20.0, so the refusal is specified where it runs.

## Evidence
`spec/amber/server/rfc_9112_spec.cr` "RFC 9112 §6.1 Transfer-Encoding on an HTTP/1.0 request" (Crystal 1.22 and later): `chunked` with a valid body, `gzip`, `Chunked`, lowercase field name, an empty value, and Transfer-Encoding with Content-Length in both orders each get exactly 400, close and zero calls, on the peek path and the gets path; on the parent commit `chunked` dispatches and `gzip` answers 501. `spec/amber/server/unread_request_body_spec.cr` "an HTTP/1.0 request with Transfer-Encoding" runs on every compiler against a real server, deadlines on and off. Run results are in the pull request's Testing section.

## Rejected
- Refusing only in `RequestLoop#valid_length?` from the parsed request: Crystal answers 501 for `gzip` before a request exists, so the version is lost and the answer would differ by coding.
- Gating the refusal to Crystal 1.22 and later: Crystal 1.20 and 1.21 would keep decoding an HTTP/1.0 chunked body, and the pre-1.22 refusal path already exists.
- Ignoring the field and framing by Content-Length (also permitted by RFC 9112 section 6.1's "treat as faulty"): it would read a body the client framed differently, which is the desync this rule prevents.

## What would change it
A Crystal release whose parser refuses Transfer-Encoding on HTTP/1.0 itself (then Amber's check is removed for that release), or an RFC errata relaxing section 6.1.
