# 0087. Write the status line before grouping response fields

Date: 2026-12-30. Pull request: pending. Issue: #1496.

## What was chosen

While handling a request on a connection with deadlines, send the exact
`HTTP/1.1 200 OK` status line first. Collect the following whole field
pieces and final blank line in up to 1,024 bytes of stack space. At the
first piece that exceeds the space left, send the prefix and write that
piece and every later one separately. Other status lines use Crystal's
writer.

## Why

Each write publishes a deadline and restores the previous one. A short
head needs only two writes. The status line starts the timer before the
fields are visited and gives a CONNECT writer a place to suspend before
handoff. The bounded prefix lies below the first 64 KiB progress threshold
of a fresh response. Keeping the later pieces intact preserves which write
earns each extension. An early refusal can still carry prior progress.

## Evidence

In `spec/amber/server/response_head_writes_spec.cr`, the short response
with two X fields, a length and a body takes three writes instead of 20
on the parent. The table checks the exact fit, overflow and progress
boundaries. The suspended CONNECT examples in
`spec/amber/server/request_loop_spec.cr` failed when the blank line went
out with the status line. These results are unverified until CI runs.

## Rejected

- Sharing a deadline across the head leaves each trip through the
  connection in place. The server measurements in #1496 found no clear
  gain for #2492.
- Refilling the buffer after overflow could move a progress extension
  across a write the client has yet to accept.

## What would change it

Revisit the buffer size if measured response heads routinely spill and
a different size reduces instructions without moving a progress boundary.
