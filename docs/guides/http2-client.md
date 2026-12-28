# HTTP/2 client

## Make one request

Save this as `hello.cr` in an Amber project and run `crystal-alpha run hello.cr`.

```crystal
require "amber"
require "amber/tls"

client = Amber::HTTP2::Client.new("example.com", tls: true)
begin
  response = client.get("/")
  STDOUT << "#{client.protocol} #{response.status_code}\n" << response.body
ensure
  client.close
end
```

Check `client.protocol` after the request. When the TLS server selects `h2` through ALPN, the client reports `HTTP2` ([spec/amber/http2/client/tls_client_spec.cr:59](../../spec/amber/http2/client/tls_client_spec.cr#L59 "speaks HTTP/2 to a server that picks h2 in ALPN")).
A server that offers only `http/1.1` gets `HTTP1_1` instead ([spec/amber/http2/client/tls_client_spec.cr:93](../../spec/amber/http2/client/tls_client_spec.cr#L93 "carries on over HTTP/1.1 with a server that offers only http/1.1")).

For the remaining examples, run a local service on port 3000 and substitute your own paths. Set `h2c: true` for a server that accepts plaintext HTTP/2 directly ([spec/amber/http2/client/h2c_client_spec.cr:93](../../spec/amber/http2/client/h2c_client_spec.cr#L93 "fetches a response over h2c with prior knowledge")).
Omit that option for plaintext HTTP/1.1 ([spec/amber/http2/client/h2c_client_spec.cr:337](../../spec/amber/http2/client/h2c_client_spec.cr#L337 "speaks HTTP/1.1 in plaintext without h2c, with the same response shape")).

## Reuse a client

Share one client across requests to the same origin. Each worker below signals completion even if its request fails.

```crystal
require "amber"

client = Amber::HTTP2::Client.new("127.0.0.1", 3000, h2c: true)
done = Channel(Nil).new
begin
  5.times do |index|
    spawn do
      response = client.get("/items/#{index}")
      STDOUT << "#{index} #{response.status_code}\n"
    rescue error : Amber::HTTP2::Client::Error
      STDERR << "#{index} #{error.message}\n"
    ensure
      done.send(nil)
    end
  end
  5.times { done.receive }
ensure
  client.close
end
```

Before the server’s `SETTINGS` arrive, the client assumes a limit of 100 concurrent streams. With all 100 open, request 101 waits ([spec/amber/http2/client/hostile_server_spec.cr:568](../../spec/amber/http2/client/hostile_server_spec.cr#L568 "holds request 101")).
A server that permits only one stream can reject overlapping requests during startup with `REFUSED_STREAM` ([spec/amber/http2/client/hostile_server_spec.cr:179](../../spec/amber/http2/client/hostile_server_spec.cr#L179 "keeps to the server's SETTINGS_MAX_CONCURRENT_STREAMS of 1")).

Once the client learns `SETTINGS_MAX_CONCURRENT_STREAMS = 1`, new requests wait while a stream is open ([spec/amber/http2/client/h2c_client_spec.cr:170](../../spec/amber/http2/client/h2c_client_spec.cr#L170 "waits for a free stream when the server allows one at a time")).
In a separate TLS test, 100 concurrent requests share one established HTTP/2 connection ([spec/amber/http2/client/tls_client_spec.cr:83](../../spec/amber/http2/client/tls_client_spec.cr#L83 "carries 100 concurrent requests on one connection")).
On HTTP/1.1, `max_http1_connections` limits the pool ([spec/amber/http2/client/request_lifecycle_spec.cr:426](../../spec/amber/http2/client/request_lifecycle_spec.cr#L426 "caps the HTTP/1.1 connections, and the requests over it wait for one")). The default is 32 ([spec/amber/docs/http2_client_guide_spec.cr:76](../../spec/amber/docs/http2_client_guide_spec.cr#L76 "uses the documented limits on a new client")).

Set `read_timeout` before starting work. Changing it during a response leaves that request's original timeout in effect ([spec/amber/http2/client/request_lifecycle_spec.cr:796](../../spec/amber/http2/client/request_lifecycle_spec.cr#L796 "keeps the read timeout a request started with, and gives the next request the new one")).
A later `get` can still succeed after `close` ([spec/amber/http2/client/h2c_client_spec.cr:325](../../spec/amber/http2/client/h2c_client_spec.cr#L325 "opens a new connection after close")).

## Stream an upload and a download

Save this example as `transfer.cr`. Pipe the upload into it and redirect the export to disk with `crystal-alpha run transfer.cr < input.bin > export.bin`.

```crystal
require "amber"

client = Amber::HTTP2::Client.new("127.0.0.1", 3000, h2c: true)
begin
  client.post("/ingest", body: STDIN)
  client.get("/large-export") do |response|
    IO.copy(response.body_io, STDOUT)
  end
ensure
  client.close
end
```

A pipe reader streams the upload without a preset content length ([spec/amber/http2/client/h2c_client_spec.cr:203](../../spec/amber/http2/client/h2c_client_spec.cr#L203 "streams a body from an IO")).
For downloads, read `response.body_io` inside the block ([spec/amber/http2/client/h2c_client_spec.cr:127](../../spec/amber/http2/client/h2c_client_spec.cr#L127 "streams the body through body_io in the block form")).
The block can read a 5,000-byte plain response with a 1,000-byte buffering limit. Without the block, both the plain and gzip-decoded versions exceed that limit ([spec/amber/http2/client/request_lifecycle_spec.cr:224](../../spec/amber/http2/client/request_lifecycle_spec.cr#L224 "bounds the bodies the non-block forms read, plain and decoded, over HTTP/2")).

After a partial read, the next HTTP/2 request can still succeed ([spec/amber/http2/client/h2c_client_spec.cr:144](../../spec/amber/http2/client/h2c_client_spec.cr#L144 "keeps the connection usable after a block that leaves the body unread")).

The default `max_response_body_bytesize` is 64 MiB (67,108,864 bytes) ([spec/amber/docs/http2_client_guide_spec.cr:76](../../spec/amber/docs/http2_client_guide_spec.cr#L76 "uses the documented limits on a new client")).
Buffered reads accept exactly the limit, including an empty body at zero ([spec/amber/http2/client/h2c_client_spec.cr:243](../../spec/amber/http2/client/h2c_client_spec.cr#L243 "buffers zero bytes of a 200 response and exactly a thousand bytes at the raised cap")).
One extra byte raises `ResponseTooLargeError` ([spec/amber/http2/client/h2c_client_spec.cr:261](../../spec/amber/http2/client/h2c_client_spec.cr#L261 "refuses the first byte at zero and the thousand-and-first byte at a thousand")).
Decoding has its own limits. Exceeding `deflate_decode_limits.max_output_bytes` with gzip raises `DecodingError` ([spec/amber/http2/client/request_lifecycle_spec.cr:888](../../spec/amber/http2/client/request_lifecycle_spec.cr#L888 "decodes under the limits given to the constructor")). Trailing data after a deflate stream can raise the same error ([spec/amber/http2/client/request_lifecycle_spec.cr:870](../../spec/amber/http2/client/request_lifecycle_spec.cr#L870 "cuts off coded bytes that follow the end of the coded stream past the body limit")).

## Set timeouts and cancel a request

Use a separate signal for each request. Here a second fiber asks the client to cancel a slow request after two seconds.

```crystal
require "amber"

client = Amber::HTTP2::Client.new("127.0.0.1", 3000, h2c: true,
  response_head_timeout: 5.seconds, body_read_timeout: 10.seconds,
  request_timeout: 30.seconds)
abandon = Channel(Nil).new
begin
  spawn do
    sleep 2.seconds
    abandon.close
  end
  request = HTTP::Request.new("GET", "/slow")
  STDOUT << client.exec(request, abandon: abandon).body
rescue error : Amber::HTTP2::Client::AbandonedError
  STDERR << "#{error.message}\n"
ensure
  client.close
end
```

Closing `abandon` while waiting for an HTTP/2 response raises `AbandonedError` and leaves the connection available to other streams ([spec/amber/http2/client/abandon_spec.cr:346](../../spec/amber/http2/client/abandon_spec.cr#L346 "resets an HTTP/2 stream waiting on its response, leaving the connection to others")).
On HTTP/1.1 the client frees the pool slot ([spec/amber/http2/client/abandon_spec.cr:176](../../spec/amber/http2/client/abandon_spec.cr#L176 "ends an HTTP/1.1 request waiting on its upstream at once and gives its place back")).

A block that reads `response.body_io` after the signal gets `AbandonedError`, even when the whole HTTP/2 response had already arrived ([spec/amber/http2/client/request_lifecycle_spec.cr:1378](../../spec/amber/http2/client/request_lifecycle_spec.cr#L1378 "raises AbandonedError in the block form")).
The same read raises `TimeoutError` once `request_timeout` has passed ([spec/amber/http2/client/request_lifecycle_spec.cr:1503](../../spec/amber/http2/client/request_lifecycle_spec.cr#L1503 "raises TimeoutError on the next read once the request timeout has passed")).
An HTTP/2 body whose bytes were all read before the signal still ends normally ([spec/amber/http2/client/request_lifecycle_spec.cr:1549](../../spec/amber/http2/client/request_lifecycle_spec.cr#L1549 "ends a body cleanly, with its trailers, when the signal fires after its last byte was read")).

| Setting | When to use it |
|---|---|
| `read_timeout` | Set the fallback for a stalled head or body ([spec/amber/http2/client/request_lifecycle_spec.cr:1038](../../spec/amber/http2/client/request_lifecycle_spec.cr#L1038 "lets the read timeout govern head and body when neither is set")). It defaults to 60 seconds ([spec/amber/docs/http2_client_guide_spec.cr:76](../../spec/amber/docs/http2_client_guide_spec.cr#L76 "uses the documented limits on a new client")). |
| `response_head_timeout` | Bound the wait for the complete head even if an HTTP/1.1 server trickles bytes ([spec/amber/http2/client/request_lifecycle_spec.cr:957](../../spec/amber/http2/client/request_lifecycle_spec.cr#L957 "times a trickled HTTP/1.1 head out at the response head timeout")). |
| `body_read_timeout` | Limit a body stall after the HTTP/2 response head arrives ([spec/amber/http2/client/request_lifecycle_spec.cr:1018](../../spec/amber/http2/client/request_lifecycle_spec.cr#L1018 "times a stalled HTTP/2 body out at the body read timeout, not the head bound")). |
| `request_timeout` | Bound a trickling HTTP/2 response even when each read finishes in time ([spec/amber/http2/client/request_lifecycle_spec.cr:773](../../spec/amber/http2/client/request_lifecycle_spec.cr#L773 "bounds the whole request while each read stays within the read timeout")). |
| `ping_timeout` | The default is 20 seconds ([spec/amber/docs/http2_client_guide_spec.cr:76](../../spec/amber/docs/http2_client_guide_spec.cr#L76 "uses the documented limits on a new client")). A quiet peer can answer a PING and continue ([spec/amber/http2/client/hostile_server_spec.cr:324](../../spec/amber/http2/client/hostile_server_spec.cr#L324 "allows a 300 ms wait inside the read and PING deadlines")). Continued silence raises `TimeoutError` ([spec/amber/http2/client/hostile_server_spec.cr:358](../../spec/amber/http2/client/hostile_server_spec.cr#L358 "times out after a missing PING acknowledgment")). |

Every timeout of the client takes one nanosecond through 2,147,483,647 milliseconds: `connect_timeout`, `read_timeout`, `response_head_timeout`, `body_read_timeout`, `request_timeout`, `idle_timeout` and `ping_timeout` ([spec/amber/http2/client/h2c_client_spec.cr:664](../../spec/amber/http2/client/h2c_client_spec.cr#L664 "in the constructor and through the setter")), and the property `http1_idle_timeout` ([spec/amber/http2/client/h2c_client_spec.cr:700](../../spec/amber/http2/client/h2c_client_spec.cr#L700 "takes http1_idle_timeout")).
Zero, a negative span and one nanosecond past the maximum raise `ArgumentError` ([spec/amber/http2/client/h2c_client_spec.cr:677](../../spec/amber/http2/client/h2c_client_spec.cr#L677 "in the constructor, and in the setter, which keeps the last value")).
`response_head_timeout`, `body_read_timeout` and `request_timeout` also take nil, their default ([spec/amber/http2/client/h2c_client_spec.cr:689](../../spec/amber/http2/client/h2c_client_spec.cr#L689 "takes nil for")).

An HTTP/2 connection with no open request closes once `idle_timeout` has passed since the last response, whatever `ping_timeout` is ([spec/amber/http2/client/h2c_client_spec.cr:603](../../spec/amber/http2/client/h2c_client_spec.cr#L603 "sends GOAWAY at the idle timeout after the last response")). The next request opens a new connection.

## Handle errors

```crystal
require "amber"

client = Amber::HTTP2::Client.new("127.0.0.1", 3000, h2c: true)
begin
  STDOUT << client.get("/data").body
rescue error : Amber::HTTP2::Client::TimeoutError
  STDERR << "Request timed out (#{error.message})\n"
rescue error : Amber::HTTP2::Client::StreamRefusedError
  STDERR << "Stream refused (#{error.error_code})\n"
rescue error : Amber::HTTP2::Client::Error
  STDERR << "#{error.message}\n"
ensure
  client.close
end
```

A refused TCP connection raises `ConnectionFailedError` ([spec/amber/http2/client/h2c_client_spec.cr:380](../../spec/amber/http2/client/h2c_client_spec.cr#L380 "raises a connection failure for a closed port")).
For an HTTP/2 `REFUSED_STREAM`, the client can retry even a POST with a string body ([spec/amber/http2/client/hostile_server_spec.cr:111](../../spec/amber/http2/client/hostile_server_spec.cr#L111 "replays a request the server answered with REFUSED_STREAM")).
The default `max_retries` is three ([spec/amber/docs/http2_client_guide_spec.cr:76](../../spec/amber/docs/http2_client_guide_spec.cr#L76 "uses the documented limits on a new client")). Three retries allow a fourth attempt ([spec/amber/http2/client/hostile_server_spec.cr:271](../../spec/amber/http2/client/hostile_server_spec.cr#L271 "returns the fourth response after three refusals")).
If every attempt is refused, `StreamRefusedError` exposes the reset code ([spec/amber/http2/client/hostile_server_spec.cr:297](../../spec/amber/http2/client/hostile_server_spec.cr#L297 "refusals with")).

Use `response.was_retried?` to check for a retry. The block form of `get` returns the block’s value ([spec/amber/http2/client/request_lifecycle_spec.cr:906](../../spec/amber/http2/client/request_lifecycle_spec.cr#L906 "is true when the server refused the first attempt with REFUSED_STREAM")).

A `GOAWAY` can let a stream at the last accepted ID finish even with `INTERNAL_ERROR` ([spec/amber/http2/client/request_lifecycle_spec.cr:755](../../spec/amber/http2/client/request_lifecycle_spec.cr#L755 "lets the streams at or below its last stream id finish")).
Unanswered GETs above the last ID can retry on a new connection ([spec/amber/http2/client/hostile_server_spec.cr:80](../../spec/amber/http2/client/hostile_server_spec.cr#L80 "replays the requests above a GOAWAY's last stream id on a new connection")).
If the response has already started and `GOAWAY` cuts it off, the client raises `ConnectionLostError` and runs the block only once ([spec/amber/http2/client/request_lifecycle_spec.cr:174](../../spec/amber/http2/client/request_lifecycle_spec.cr#L174 "runs the block once when a GOAWAY cuts off a response that has begun")).

An invalid HTTP/1.1 status code such as `2x0` raises `InvalidResponseError` ([spec/amber/http2/client/http1_session_hygiene_spec.cr:512](../../spec/amber/http2/client/http1_session_hygiene_spec.cr#L512 "closes the session on a malformed response head")).
The HTTP/1.1 status line can occupy 4,096 bytes including CRLF ([spec/amber/allocation_ceilings/http1_status_line_allocation_spec.cr:86](../../spec/amber/allocation_ceilings/http1_status_line_allocation_spec.cr#L86 "is read within its ceiling")).
A 4,097-byte status line raises `InvalidResponseError` ([spec/amber/allocation_ceilings/http1_status_line_allocation_spec.cr:102](../../spec/amber/allocation_ceilings/http1_status_line_allocation_spec.cr#L102 "is refused with InvalidResponseError within its ceiling")).
The client accepts five `103 Early Hints` replies ([spec/amber/http2/client/http1_interim_response_spec.cr:169](../../spec/amber/http2/client/http1_interim_response_spec.cr#L169 "reads past all five to the 200")) and raises `InvalidResponseError` on the sixth ([spec/amber/http2/client/http1_interim_response_spec.cr:179](../../spec/amber/http2/client/http1_interim_response_spec.cr#L179 "raises InvalidResponseError")).
An HTTP/1.1 header section may hold 16,384 bytes of fields when it arrives in one read ([spec/amber/http2/client/http1_final_header_section_spec.cr:245](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L245 "is read in one piece")); one byte more raises `InvalidResponseError` ([spec/amber/http2/client/http1_final_header_section_spec.cr:263](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L263 "raises InvalidResponseError for 16,385 bytes in one piece")).
The limit is the stdlib parser's count, which leaves out the line end of a line that spans reads, so the longest section the client reads is 32,765 bytes ([spec/amber/http2/client/http1_final_header_section_spec.cr:289](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L289 "reads 32,765 bytes of fields a byte at a time")).
A line that is no header field, such as `NoColon` or `Bad Header: x`, raises `InvalidResponseError` too ([spec/amber/http2/client/http1_final_header_section_spec.cr:338](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L338 "raises InvalidResponseError for")).
`Transfer-Encoding: chunked` is decoded in any letter case ([spec/amber/http2/client/http1_final_header_section_spec.cr:395](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L395 "decodes the transfer coding sent as")), and the spaces and tabs after the value are no part of it; any other coding raises `InvalidResponseError` ([spec/amber/http2/client/http1_final_header_section_spec.cr:409](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L409 "raises InvalidResponseError for the transfer coding sent as")).
A `Content-Length` that is no decimal number within `UInt64` raises `InvalidResponseError` ([spec/amber/http2/client/http1_final_header_section_spec.cr:451](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L451 "raises InvalidResponseError for the Content-Length")), and `Connection: close` followed by a space or a tab ends the connection ([spec/amber/http2/client/http1_final_header_section_spec.cr:477](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L477 "keeps no idle session after Connection sent as")).
A response head the server cuts off raises `ConnectionLostError`, inside the status line ([spec/amber/http2/client/http1_final_header_section_spec.cr:557](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L557 "raises ConnectionLostError")), after an interim response ([spec/amber/http2/client/http1_final_header_section_spec.cr:569](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L569 "raises ConnectionLostError")) and inside the header section ([spec/amber/http2/client/http1_final_header_section_spec.cr:542](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L542 "raises ConnectionLostError")).
A request its caller abandons while the head is read raises `AbandonedError`, and its cause says that this client shut the connection down ([spec/amber/http2/client/http1_final_header_section_spec.cr:596](../../spec/amber/http2/client/http1_final_header_section_spec.cr#L596 "raises AbandonedError whose cause is the ConnectionLostError that names this client's shutdown")).
