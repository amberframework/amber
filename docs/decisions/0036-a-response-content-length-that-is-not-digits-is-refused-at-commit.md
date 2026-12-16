# 0036. A response Content-Length that is not digits is refused when the headers commit

Date: 2026-12-15. Pull request: #2081. Issue: #2038.

## What was chosen
When a response commits its headers, a `Content-Length` field that is not 1*DIGIT within `UInt64` (0 to 18446744073709551615, leading zeros allowed) makes the committing call raise `Amber::Server::InvalidContentLength`, an `ArgumentError` whose message quotes the value: "Response Content-Length "5x" is not 1*DIGIT within UInt64 (RFC 9110 section 8.6); the response was not sent". The check runs before any byte is written, on both protocols: `Amber::Server::SlotResponse#write_headers` (HTTP/1.1) and `Amber::HTTP2::StreamResponse#write_headers` (HTTP/2), so the first write past the buffer, a flush, the response's `close`, and HTTP/1.1's `upgrade` are all covered. One rule, `InvalidContentLength.declared_length`, decides it, and both outputs read their body limit through it. Refused: a sign (`+5`, `-1`), whitespace (` 5`), a prefix (`0x5`), an underscore (`5_0`), an empty value, a value past `UInt64::MAX`, and two values in one field or in repeated fields (`5, 5`). On HTTP/1.1, a 1xx or 204 response has the field removed before its head is written (RFC 9110 section 8.6), so there it is never checked. When the committing call is the server's own close after the handler returned, the server logs the error and nothing malformed leaves: HTTP/1.1 closes the connection with no response bytes, and HTTP/2 resets the stream with RST_STREAM INTERNAL_ERROR and sends no HEADERS; the connection's other streams carry on.

## Why
RFC 9110 section 8.6 defines `Content-Length` as 1*DIGIT, so any other value makes the response malformed, and RFC 9112 section 6.3 tells a client to treat an invalid length as an unrecoverable framing error. Before this change Amber sent such a field as written and put no limit on the body (#2038). Only a handler that writes the field itself can make a bad value, since `content_length=` always writes digits; raising tells that handler about its bug at the call that commits it, where a dropped field would hide it. `String#to_u64?` alone accepts `+5`, so the rule checks every byte is a digit before converting.

## Evidence
`spec/amber/server/response_content_length_spec.cr` and `spec/amber/http2/response_body_limits_spec.cr`: on the parent commit the handler sees no error and the client receives the bad field (with every body byte for the values the old parse read as no limit); on this change the handler's flush raises `InvalidContentLength` with its exact message, the HTTP/1.1 wire is empty and the loop ends the connection, and the HTTP/2 stream gets only RST_STREAM INTERNAL_ERROR while the next stream is answered. `"0"`, `"007"`, `"18446744073709551615"` and `content_length = 5` are sent as written, with the limit of decisions 0017 and 0034 (pull request Testing section).

## Rejected
- Dropping the field and framing the body another way (chunked on HTTP/1.1, plain DATA on HTTP/2): the response would stay valid, but the handler would never learn its length was wrong, and a client would get a body of a length nobody declared.
- Checking in `content_length=`: it only writes digits; the bad values come from writing the field directly.
- Sending a 500 in place of the response at the server's own close: on HTTP/1.1 the head has already started (`SlotResponse` refuses a reset once it has), and on both protocols a replacement status would hide which response failed; closing the connection or resetting the stream is what decision 0017 and 0034 already do for a response that cannot be sent as declared.

## What would change it
An RFC 9110 successor that widens the `Content-Length` grammar, or a framework need to accept a handler-written field Amber should normalize (such as stripping leading zeros) instead of sending as written.
