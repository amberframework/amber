# 0083. `redirect_back` answers 400 only for a malformed Referer

Date: 2026-12-23.

## What was chosen

`redirect_back` without a `fallback_location` raises when it cannot use the `Referer` header. The status says who can put it right:

| Referer | Status |
|---|---|
| Missing or empty | 500 |
| A URL that `redirect_back` does not follow: another host, a step down to `http`, another scheme | 500 |
| Not allowed by the standard: a space, a control character, a byte outside ASCII, a `%` without two hexadecimal digits, a port that is not a number, broken brackets around the host, an `http` address without a host, a fragment, user information (`user@`) | 400 |

The 400 is for a `Referer` that `redirect_back` cannot use. One on the application's own host is followed (302) even with a fragment, although a browser leaves the fragment out.

A host in the form RFC 3986 section 3.2.2 keeps for later address versions (`[v1.a]`) is well formed. It is another host, so it is a 500.

The 400 for user information says "The Referer header holds user information, which a client may not send". It never repeats the value, and neither does the 400 for any other value with an `@`, because either can hold a password. Other malformed values are quoted, up to 100 characters.

A refused `fallback_location` and a refused `redirect_to` stay at 500. The 400 is `Exceptions::Controller::MalformedReferer`, a subclass of `Exceptions::Controller::Redirect`, so one `rescue` still covers both.

## Why

[RFC 9110 section 15.5.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.5.1) gives 400 to a request the server will not process because of something it sees as the client's error, such as malformed syntax. [Section 15.6.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.6.1) gives 500 to a condition the server did not expect.

[Section 10.1.3](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.1.3) defines `Referer` as an absolute or partial URI. It tells clients to leave the field out or send `about:blank` when the page has no address of its own, and to leave it out on the way from a secure page to an insecure one. A visitor who follows a link from another site also sends a correct request. In each of these cases the client did what the standard says, and the action has no page for a normal visitor. That is the application's to fix, with a `fallback_location`, and a 500 puts it in the error log with that advice.

A value that is no URI breaks the syntax of the field, and the same section forbids a client to send a fragment or user information. Sending the same request again cannot succeed, which is what a 400 says.

`redirect_to` gets a location from the application. Amber cannot tell whether it came from the request, so the application decides: it rescues the refusal and answers as it sees fit.

## Evidence

`spec/amber/controller/malformed_referer_spec.cr` holds both lists of values, each format, and an application without the `Error` pipe.

## Rejected

- 400 for every refused `Referer`: it blames visitors who come from another site, and hides an action that fails for them from the error log.
- 500 for every refused `Referer`: a client that sends broken headers could fill the error log.
- Refusing the characters `` \ ^ ` { | } [ ] `` after the host: RFC 3986 leaves them out there, but browsers send them in a query.
- Refusing a port above 65535: RFC 3986 sets no upper bound, so the value is a correct URI.
- Making the 400 a `BadRequest`: a `rescue` of `Redirect`, which the beta.24 notes recommend, would miss it.

## What would change it

Revisit if `redirect_back` gets a default page of its own, so that a normal visit can no longer fail.
