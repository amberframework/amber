# 0021. Decide HTTP/1 connection reuse when the response headers are written

Date: 2026-12-12. Pull request: #1883. Issue: #1696.

Numbered 0014 until it was renumbered for #2020, since other records shared that number. Its old file name was `0014-http1-final-response-framing.md`.

## What was chosen
SlotOutput checks framing and shutdown immediately before Crystal writes the response headers. SlotResponse remembers a final response independently of the mutable headers. An HTTP/1.0 body without a length needs EOF, so Amber sends `close`. When Amber forces closure, it removes the `keep-alive` option and its `Keep-Alive` fields while preserving the other field names the handler listed in `Connection` ([RFC 9110 §7.6.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-7.6.1)).

[RFC 9112 §6.3](https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3) ends a bodyless response at its headers. The handler can still change the status while bytes are buffered. At the first write to the transport, SlotOutput commits the headers and discards buffered content for informational, 204 and 304 responses before the standard output selects chunked encoding. HEAD keeps its existing representation-length handling.

Before sending headers, the writer removes Content-Length and Transfer-Encoding on informational and 204 responses. HEAD and 304 can retain representation metadata. When both fields are present, HTTP/1.1 keeps Transfer-Encoding and omits Content-Length. HTTP/1.0 drops Transfer-Encoding and can retain Content-Length. See [RFC 9112 §§6.1–6.3](https://www.rfc-editor.org/rfc/rfc9112.html#section-6.1). A transport failure during a header write ends the response and the connection. The original IO error is the cause of the client write error. This also applies to refusals generated before handler dispatch. A failed header retires both the output and the response so that even a handler catching the error cannot reset them or write again.

A successful CONNECT hands all later bytes to the installed handler. Amber removes HTTP framing fields before the handoff. If the application selects success without installing a handler, Amber returns an empty 501 Not Implemented and closes. This is Amber's fallback for an unavailable operation. An ordinary refusal such as 403 keeps its own status and follows normal HTTP framing. See [RFC 9110 §9.3.6](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.3.6) and [RFC 9112 §6.3](https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3).

On Crystal 1.22 and later the request loop hands off the connection deadline after retiring the response and draining any remaining request body, immediately before calling the installed owner. The deadline processor leaves that callback intact. A failed header write cancels the callback and ends the connection, including a write made directly by the upgrade API. Earlier Crystal versions retain their standard processor and deadline wrapper.

A provisional owner on a refused CONNECT does not take the connection. The loop restores the idle deadline after the buffered refusal has committed. A successful CONNECT cannot be reset after commitment. Cancellation is terminal even when the transport fails before it finishes the status line. The request must have no content, so absent and zero lengths are allowed. Amber rejects a positive length or the parser-supported chunked coding with 400 and close before dispatch. An unsupported coding such as gzip gets 501 from the Crystal parser before CONNECT validation.

[RFC 9110 §15.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.2) distinguishes interim responses from a final result. A low-level writer can send informational headers. The handler has one final response slot. If that slot still holds an informational status at commitment, Amber sends an empty 500 and closes. A 101 with a registered protocol owner is the exception. This prevents a later request from receiving the first request's final status. The 500 is Amber's application-error policy.

A content-free CONNECT can still have a zero-length reader. Suppress deferred Continue on that reader and skip the drain when no bytes remain. Even a read at EOF could otherwise send HTTP bytes after ownership has changed.

Header commitment also fixes the 101 owner. After the 101 headers, reset, a second upgrade and callback replacement raise IO::Error. Ordinary responses keep their existing callback assignment window until retirement. A failed body write or flush retires the response even when the handler catches the client error. The loop checks that the declared request content is complete before invoking the owner. A pending drain runs under the existing request body deadline. Processor shutdown can interrupt that read after the application has returned. A short read, a timeout or an interrupted drain ends the connection without transferring it.

When a validated HTTP/1.1 upgrade request carries Expect with 100-continue, resolve that expectation before the application can commit the switch. Disable the reader's deferred Continue first, so neither a body read nor a later drain can append HTTP bytes after 101. The upgrade check accepts a single case-insensitive value after stripping outer SP and HTAB. CONNECT suppresses the deferred interim response. Ordinary requests retain their prior behavior. Expectation lists, unsupported values and ordinary HTTP/1.0 handling belong to [#1731](https://github.com/amberframework/amber/issues/1731). See [RFC 9110 §7.8](https://www.rfc-editor.org/rfc/rfc9110.html#section-7.8).

An explicit close can retire the output before the response. Check the committed owner before entering the counted call and inside its lock so the same refusal survives that interval. After a terminal failure the transport may still hold pending bytes. The request loop checks response retirement and successful output release before its last transport flush. It never retries that failed buffer.

The 101 owner is fixed before the first header byte is written. A reentrant callback cannot reset that choice while the status line is in flight. Reset and owner assignment recheck the decision inside the output lock. If a transport fails during a response write, the loop shuts down the underlying socket’s write half before the server closes its buffered IO. That close may otherwise send the pending prefix again.

For HTTP/1.0, remove Transfer-Encoding before Crystal selects chunks at the first write. At buffered close, remove it before Crystal computes the length. A response flushed early without a length still ends at EOF. The wire carries raw content in either case.

Crystal's buffered close would attempt the failed bytes again. After a terminal writer failure Amber discards the pending byte count before shutting down the socket write half. Crystal's buffer has no public discard operation. The code uses the address of its existing Int32 count only for the immediate assignment. This dependency is specific to the supported buffered writer implementation. The loopback test counts actual unbuffered writes through server close.

Before the status line starts, an application can reset a pending response or select its status. The version, status and reason are fixed once the write starts. The committed CONNECT decision comes from the recorded handoff, independent of the application's mutable status. A reset after an ordinary flush raises IO::Error while preserving the existing callback setter window on ordinary responses. A partial chunk terminator or its failed final flush ends reuse.

## Why
A buffered response can acquire a length when the output closes. A flush can commit the same headers earlier, when only EOF can delimit the body. Crystal also resets the headers in `respond_with_status`. HTTP/1.0 requires an explicit keep-alive option. If that option disappears, the response announces close while its headers are still mutable. Remembering the decision lets the loop honor a client close across that reset and prevents a later header change from reopening a close-delimited connection.

The handler may still consume the body after flushing. When the handler returns, the loop checks the original body before closing buffered output and again before reuse. An unread body ends reuse under [RFC 9112 §9.3](https://www.rfc-editor.org/rfc/rfc9112.html#section-9.3). Headers already sent remain intact.

Shutdown can start inside a handler before it flushes. The server and each connection share a single atomic flag so the writer can observe that decision at the first header write, as recommended by [RFC 9112 §9.6](https://www.rfc-editor.org/rfc/rfc9112.html#section-9.6). A retained response holds the flag without retaining the server's handler or the connection through it.

Each processor tracks its head readers once per connection. The reader marks the wait before testing the shutdown flag. Shutdown can then interrupt a pending read without closing an active handler's input. The loop checks the flag again after a read because the socket may already have buffered the next request. It releases the registration before passing ownership to an upgrade handler and on every exit. Only the small shutdown flag reaches a response.

For a socket, shutdown interrupts only the read half. At registration, Amber follows the input side of each replay, stapled pair and TLS wrapper to find the socket. Crystal 1.22 stores the input in `IO::Stapled`’s `@reader` and exposes no accessor. Closing the pair itself can leave the input blocked or close both sides, depending on `sync_close`. Loopback cases cover both settings and a nested replay. An independent writer stays usable after a blocked first or second head read ends. The separate TLS listener coverage is tracked in [#1942](https://github.com/amberframework/amber/issues/1942).

## Evidence
The loopback examples in `spec/amber/server/http1_shutdown_spec.cr` hold the second peek at two points. One waits for new bytes and the other already has a complete request. With deadlines both enabled and disabled, the processor must return within two seconds after shutdown, leave just one dispatch and release the registration. Another example reads a body inside the active handler after shutdown begins.

The shutdown examples in `spec/amber/server/rfc_9112_spec.cr` check before processing, inside the handler on either side of a flush, and on return with the body still buffered. They compare exact bytes, count dispatches, verify the input cursor and check deadline registration. The unread-body examples cover fixed lengths, incomplete EOF, the terminating chunk and an earlier flush.

The HTTP/1.1 handler examples in `spec/amber/server/rfc_9112_spec.cr` change a close token before or after flush. Only a transmitted close prevents a second dispatch in those cases. The HTTP/1.0 examples in `spec/amber/server/rfc_9112_spec.cr` put a second request after a flushed response. They check the response bytes and handler calls for a missing length, a declared length, a buffered body and a bodyless status. The forced-close cases check both nominated fields and their options before and after the handler changes the committed headers. See RFC 9112 sections 6.3, 9.3 and 9.6.

## Rejected
Checking the flag only before starting a read leaves an idle reader blocked once the reaper stops. Closing every connection at once would interrupt active handlers. A registry lock around every request would serialize readers on otherwise independent connections.

Waiting until the deadline handler returns would miss an explicit flush inside that handler. Storing a reference to the processor in a response would keep the handler reachable after retirement.

Closing every HTTP/1.0 connection would discard valid keep-alive requests. Deciding after the handler returns would allow an earlier flush to advertise keep-alive on a response that requires EOF.

## What would change it
Revisit this hook if Crystal exposes the framing decision directly or changes how its output writes headers. The same wire examples must pass.
