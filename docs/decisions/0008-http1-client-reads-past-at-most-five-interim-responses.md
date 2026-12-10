# 0008. Amber's HTTP/1.1 client reads past at most five interim responses

Date: 2026-12-10. Pull request: (this pull request). Issue: none.

## What was chosen
`Amber::HTTP2::Client::HTTP1Session#send_request` reads response heads until the final one: an interim response (1xx other than 101) is read and dropped, and a 101 Switching Protocols is returned as the response. One request may receive at most `HTTP1Session::MAX_INTERIM_RESPONSES` = 5 interim responses; the sixth raises `InvalidResponseError` ("The server sent more than 5 interim (1xx) responses before its final response") and the session is closed.

## Why
RFC 9110 section 15.2: a 1xx response is interim; the client keeps waiting for the final response to the same request. Reading the first head only returned a 103 Early Hints or a 100 Continue as the answer and left the real answer on the connection, where the next request on that session would read it. The RFC sets no number of interim responses, so a bound is needed to keep a server from holding a request with an endless run of 1xx heads; five is the bound Go's HTTP client uses (`max1xxResponses` in `net/http/transport.go`), and no common server sends more than two (100, then 103).

## Evidence
`spec/amber/http2/client/http1_interim_response_spec.cr`: on the parent commit the 103, two-1xx and five-1xx examples fail (the 103 or 100 is returned as the response, and the next request reads the earlier answer); on this branch they pass, the sixth interim response raises the error above, and a 101 is still returned.

## Rejected
- No bound: the response head timeout limits the time, but not the number of heads parsed in it.
- Returning interim responses to the caller: no caller in Amber acts on them, and stdlib's `HTTP::Client::Response` has no place for them.

## What would change it
A server Amber's client talks to that sends more than five interim responses for one request as normal behavior.
