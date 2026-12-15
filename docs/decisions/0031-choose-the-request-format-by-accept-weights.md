# 0031. Choose the request format and the error page's type by Accept weights

Date: 2026-12-15. Issue: #1996.

## What was chosen

`Amber::Support::MimeTypes.get_request_format` (behind `Context#format` and the default response `Content-Type`) and the error page read the whole `Accept` list through `AcceptHeader.each_media_range`, by way of the new `AcceptHeader.preferred`: among the ranges that name a format they can serve, the one with the highest weight above 0 wins, and the earlier one wins a tie. Empty list elements are skipped and a range weighted `q=0` is never chosen. With no such range the format stays `html` and the error page stays `text/plain`. Wildcards (`*/*`, `text/*`) name no format, as before.

## Why

[RFC 9110 §12.5.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-12.5.1) makes the weights, not the order, the client's preference, and [§12.4.2](https://www.rfc-editor.org/rfc/rfc9110.html#section-12.4.2) makes `q=0` "not acceptable". [§5.6.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.6.1) makes a recipient ignore empty list elements. Both readers took the first element after a plain comma split, so `application/json;q=0, text/html` was answered with JSON and `, application/json` with HTML. `respond_with`, the schema responder and the `Accept` route constraint already read the list this way (#1560); the two readers now agree with them.

## Evidence

`spec/amber/support/mime_types_spec.cr` and `spec/amber/pipes/error_spec.cr` assert each weight, tie, empty-element, letter-case and `q=0` row; on the parent the weighted and empty-element rows give the first range's format.

## Rejected

- Keeping the first range (the old rule): it answers a format the client refused with `q=0`.
- Letting a wildcard pick a format: `*/*` says any format is fine, so the server's default (`html`, or `text/plain` on the error page) stays the answer, as before.
- Moving these readers into `respond_with`'s negotiator: they choose among a fixed set without a list of offered formats, so the shared piece is `AcceptHeader.preferred`.

## What would change it

An app-level setting for a default format, or a decision to treat equal weights by specificity (`text/html` over `text/*`) instead of order.
