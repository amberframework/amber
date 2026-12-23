# 0080. A response head the server cuts off is a lost connection, not an invalid response

Date: 2026-12-23. Pull request: #2394. Issue: #2354.

## What was chosen
When the server closes an HTTP/1.1 connection after the status line and before the empty line that ends the header section, `Amber::HTTP2::Client` raises `ConnectionLostError` with `The server closed the HTTP/1.1 connection before its response's header section ended`. This holds between two fields and inside a field, whatever the part that arrived holds: a line without its line end is not judged. A complete line that is no header field, and a section past 16,384 bytes, raise `InvalidResponseError`, also when the server closes the connection right after.

## Why
The cause the caller can act on is the closed connection: the rest of the line never arrived, so nothing shows that the server wrote a wrong one. `Content-Length: 2` with only the CR of its line end already looks like a bad value. RFC 9112 section 8 calls such a message incomplete. The two errors lead to different actions: a lost connection is worth another try, an invalid response is a defect of the server.

The message differs from `The server closed the HTTP/1.1 connection before it answered`, which stays for a connection closed before any status line, because the server may have acted on the request once it has begun to answer.

## Evidence
`spec/amber/http2/client/http1_final_header_section_spec.cr` covers the end before the status line, after it, between two fields and inside a field.

## Rejected
- `InvalidResponseError` for a cut-off field: `Content-Le` followed by the end of the connection would blame the server's header for a network failure.
- One message for every early end: the caller could not tell a request that got no answer from one whose answer had begun.

## What would change it
A caller that has to treat a head cut off partway as an invalid response, or a parser that reports the end of the input and a malformed line as different results.
