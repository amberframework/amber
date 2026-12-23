# 0080. A server error answers a fixed text and a request id

Date: 2026-12-23.

## What was chosen

Outside development, every 5xx error page is "The server could not answer this request." and a request id, as JSON, HTML or plain text. The log line for the exception carries the same id. An id is 16 random bytes, written as 32 hexadecimal digits.

A 4xx page keeps the exception's message. In development every page shows the exception.

An application's own `internal_server_error` stays in charge of its page. `request_id` is available to it.

## Why

A 5xx is an exception nobody planned for. Its message is written for the application's developers: a database driver names hosts, users and SQL in it. A 4xx tells the client what to change about the request (RFC 9110 section 15.5), and Amber or the application wrote that text for the client.

The id lets an operator find the one log line behind a visitor's report. Amber makes the id itself, because an id taken from the request could be repeated or chosen to confuse whoever reads the log.

Development is the only exception to the rule. A staging or test server can be reachable by strangers too, and an application's tests see what its visitors see.

## Evidence

`spec/amber/pipes/error_server_fault_spec.cr` holds each format in development, test and production, the statuses 499, 500, 503 and 599, and the matching log line. `spec/amber/controller/schema_server_fault_spec.cr` holds the schema answers.

## Rejected

- Hiding the message in production only: a staging server would still show it.
- Showing the messages of Amber's own exceptions with a 5xx: some quote values from the application or the request, such as the location of a refused redirect.
- Reading `X-Request-ID` from the request: the client can send any value.
- Sending the id as a response header: proxies and tracing libraries already use `X-Request-ID` for ids of their own.

## What would change it

Revisit the source of the id if Amber adds request tracing with an id of its own for every request.
