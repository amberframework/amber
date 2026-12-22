# 0078. Redirects stay on the request's host by default

Date: 2026-12-22. Pull request: none yet. Issue: none.

## What was chosen

`redirect_to` and `redirect_back` accept a path, a relative reference, and an
`http` or `https` URL whose host and port equal the request's own. Anything
else on `http` or `https` needs `allow_other_host: true`. Other schemes,
control characters and malformed URLs are refused with the option too.

On the same host, a step up from `http` to `https` is accepted. A step down
from `https` to `http` needs the option.

## Why

Locations often come from a request (`?next=`, `Referer`), and the browser
decides where they lead. Browsers follow the
[WHATWG URL rules](https://url.spec.whatwg.org/#concept-basic-url-parser):
`\` counts as `/`, tabs and line breaks are dropped, and `https:host` can name
a host. The check refuses the forms that need those rules, so it needs no
second URL parser.

An application moves visitors from `http` to `https` as a matter of course,
and an application behind a TLS proxy it has not listed in
`server.trusted_proxies` sees `http` while the browser sees `https`. A step
down takes the visitor off an encrypted connection. `HandshakeOrigin` treats
WebSocket origins the same way.

The comparison uses `CSRFOrigin`, `request.scheme` and `Host`, as decision
0074-csrf-uses-the-request-scheme-and-host.md does, so Amber has one answer
to "is this our own origin".

## Evidence

- `spec/amber/controller/redirect_location_spec.cr` holds the accepted and refused forms without the option, `redirect_other_host_spec.cr` those with it.
- `redirect_reach_spec.cr` checks that a local path is classified without an allocation.

## Rejected

- Repairing a location (trimming spaces, dropping tabs) and then checking it: a location in such a form is a mistake or an attack, and a refusal shows it.
- Accepting backslash forms with the option: `https://a.example\@b.example` is host `a.example` to a browser and `b.example` to `URI.parse`, so an application's own check of the host could be bypassed.
- Accepting `https:path`: it is a relative reference on an `https` request and another host on an `http` one.
- An application-wide setting that turns the check off: each redirect to another host is a choice made where the location is known.

## What would change it

Revisit the source of the host if Amber adds a shared public authority
resolver (see 0074-csrf-uses-the-request-scheme-and-host.md).
