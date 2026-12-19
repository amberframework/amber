# 0077. Count charset padding before label lookup

Date: 2026-12-19. Pull request: #2318. Issue: #2285.

## What was chosen
Retain the 64-byte limit on the supplied label. For an overlong label the resolver reads the stored byte count and returns nil before trimming, case folding or looking up the label. The form returns 415.

## Why
The longest alias in the [WHATWG table](https://encoding.spec.whatwg.org/encodings.json) is `cseucpkdfmtjapanese` (19 bytes, EUC-JP). The cap gives unknown labels the same outcome as lookup, and bounds the work of normalization. A real alias padded beyond 64 bytes is a deviation. [Get an encoding](https://encoding.spec.whatwg.org/#concept-encoding-get) strips surrounding ASCII whitespace first and would find UTF-8.

## Evidence
The charset examples in `spec/amber/router/parsers/form_charset_spec.cr` compute the longest label from the table and send it through the form pipeline. An unknown 64- or 65-byte label gets 415. With `utf-8`, 59 spaces give 200 and 60 give 415. A refusal leaves the action and decoder untouched.

## Rejected
Trimming first would scan arbitrary padding before enforcing the lookup budget.

## What would change it
Revisit when a supported alias exceeds the cap or a bounded parser supplies a trimmed span directly.
