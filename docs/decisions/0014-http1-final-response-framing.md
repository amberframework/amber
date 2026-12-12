# 0014. Decide HTTP/1.0 connection reuse when the response headers are written

Date: 2026-12-12. Pull request: (this pull request). Issue: #1696.

## What was chosen
SlotOutput checks the framing immediately before Crystal writes the response headers. SlotResponse remembers a final response independently of the mutable headers. A body-bearing HTTP/1.0 response without a length sends a `close` option and ends the loop. When closure is required, Amber removes `keep-alive` and keeps the other field names the handler listed in `Connection` (RFC 9110 §7.6.1).

## Why
A buffered response can acquire a length when the output closes. A flush can commit the same headers earlier, when only EOF can delimit the body. Crystal also resets the headers in `respond_with_status`. Remembering the decision lets the loop honor a client close across that reset and prevents a later header change from reopening a close-delimited connection.

## Evidence
The HTTP/1.1 handler examples in `spec/amber/server/rfc_9112_spec.cr` change a close token before or after flush. Only a transmitted close prevents a second dispatch in those cases. The HTTP/1.0 examples in `spec/amber/server/rfc_9112_spec.cr` put a second request after a flushed response. They check the response bytes and handler calls for a missing length, a declared length, a buffered body and a bodyless status. The forced-close cases check both nominated fields and their options before and after the handler changes the committed headers. See RFC 9112 sections 6.3, 9.3 and 9.6.

## Rejected
Closing every HTTP/1.0 connection would discard valid keep-alive requests. Deciding after the handler returns would allow an earlier flush to advertise keep-alive on a response that requires EOF.

## What would change it
Revisit this hook if Crystal exposes the framing decision directly or changes how its output writes headers. The same wire examples must pass.
