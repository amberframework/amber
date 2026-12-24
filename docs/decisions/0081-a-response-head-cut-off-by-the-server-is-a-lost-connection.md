# 0081. A response head the server cuts off is a lost connection, not an invalid response

Date: 2026-12-23. Pull request: #2394. Issue: #2354.

## What was chosen
When the server closes an HTTP/1.1 connection after the first byte of a response head and before the empty line that ends its header section, `Amber::HTTP2::Client` raises `ConnectionLostError`, wherever the cut falls, and the message says what had arrived:

- part of a status line (`H`, `HTTP/1.1 2`, `HTTP/1.1 200 OK` without its LF): `The server closed the HTTP/1.1 connection before its response's status line ended`
- a complete interim (1xx) response and nothing after it: `The server closed the HTTP/1.1 connection after an interim response and before its final response`
- a status line and part of a header section, between two fields or inside one: `The server closed the HTTP/1.1 connection before its response's header section ended` (`interim response's` inside a 1xx head)

A line without its line end is not judged, whatever the part that arrived holds. A complete line that is no header field, and a section past the parser's limit, raise `InvalidResponseError`, also when the server closes the connection right after. So does a status line that fills its 4,096 bytes without a line end: no later byte can make it valid.

When this client shut the connection down, by its own `close` or for a request its caller abandoned, the class is the same and the message is `The HTTP/1.1 connection was shut down by this client while the response head was read`. An abandoned request raises `AbandonedError`, and this error is its cause.

A header line folded onto the next one (obs-fold, RFC 9112 section 5.2) is a complete line that is no header field: it raises `InvalidResponseError`, as the stdlib parser refuses it.

## Why
The cause the caller can act on is the closed connection: the rest of the line never arrived, so nothing shows that the server wrote a wrong one. `HTTP/1.1 2` may be the start of `HTTP/1.1 200 OK`, and `Content-Length: 2` with only the CR of its line end already looks like a bad value. RFC 9112 section 8 calls such a message incomplete. The two errors lead to different actions: a lost connection is worth another try, an invalid response is a defect of the server.

The messages differ from `The server closed the HTTP/1.1 connection before it answered`, which stays for a connection closed before any byte of a response, because the server may have acted on the request once it has begun to answer. An interim response is the beginning of an answer.

## Evidence
`spec/amber/http2/client/http1_final_header_section_spec.cr` covers the end before the status line, at five places inside it, after one and after five interim responses, after the status line, between two fields, inside a field, the client's own close at each stage, and a request abandoned inside the header section.

## Rejected
- `InvalidResponseError` for a cut-off line: `Content-Le` or `HTTP/1.1 2` followed by the end of the connection would blame the server's head for a network failure.
- One message for every early end: the caller could not tell a request that got no answer from one whose answer had begun.
- Replacing a fold with spaces, as RFC 9112 section 5.2 asks of a user agent: the stdlib parser has no hook for it, and the same section forbids a server to send one outside the `message/http` media type.

## What would change it
A caller that has to treat a head cut off partway as an invalid response, a parser that reports the end of the input and a malformed line as different results, or a server in use that still folds header lines.
