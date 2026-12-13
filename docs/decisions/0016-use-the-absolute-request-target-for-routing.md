# 0016. Route an absolute-form request by its target URI

Date: 2026-12-13. Pull request: #1883. Issue: #1696.

## What was chosen

Check the wire Host count and syntax, then use the absolute request-target for the effective authority, path and query. Keep the target's escaped authority spelling and validate its explicit port in the range 0 through 65,535 before converting the URI. An omitted or empty port contributes no explicit port in either the target or the Host field. [RFC 3986 §3.2.3](https://www.rfc-editor.org/rfc/rfc3986.html#section-3.2.3) permits zero digits. [RFC 9110 §7.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-7.2) uses that port grammar for Host. Exact host constraints compare the hostname, so the colons in an IPv6 literal stay part of the address.

## Why

[RFC 9112 §3.2.2](https://www.rfc-editor.org/rfc/rfc9112.html#section-3.2.2) requires a Host field on HTTP/1.1 even for an absolute target. It also gives the target's authority precedence. A handler reading `headers["Host"]`, an exact Host constraint and `request.port` need to agree. Crystal initially treats the request-target as a path. Applying the parsed components to the request URI lets the route match just the path and lets the URL helper return the full address.

[RFC 9110 §§4.2.1 and 4.2.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-4.2.1) require a nonempty host for HTTP and HTTPS. A non-HTTP absolute URI without an authority has an empty effective Host. Origin-form paths and the asterisk retain their existing handling.

An exact-host constraint can receive a request directly, including on Crystal versions that use the standard request processor. It checks one complete field using the same authority grammar and leaves the request untouched. A supplied empty port is equivalent to an omitted port.

[CONNECT uses authority-form](https://www.rfc-editor.org/rfc/rfc9112.html#section-3.2.3). [RFC 9110 §9.3.6](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.3.6) requires an explicit valid port in the destination. Amber accepts TCP service ports 1 through 65535. Port 0 is reserved in the [IANA service registry](https://www.iana.org/assignments/service-names-port-numbers/service-names-port-numbers.xhtml). That destination policy is separate from the Host field's 0 through 65535 range. A valid Host cannot supply a missing destination port.

## Evidence

In `spec/amber/server/rfc_9112_spec.cr`, the example matching `/items` sends an absolute URL with port 8080 and a matching or different Host field, including trailing whitespace. The earlier loop selected the supplied port. Updating the header alone still left the router looking for the full URI as a path. The same examples check the selected route, visible authority, port, query and full URL. Separate requests cover zero, bracketed IPv6 at 65,535, a missing authority and overflow at 65,536.

## Rejected

- Trimming the field alone left its authority in charge of an absolute target.
- Rebuilding the request after parsing risked losing the original body and connection metadata.
- Parsing every target as a URI would add work to each ordinary path and change the interpretation of an origin path beginning with two slashes.

## What would change it

Use a standard-library absolute request-target API once every supported parser passes these routing, port, field-count and encoding examples without separate component assignment.
