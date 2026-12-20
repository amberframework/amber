# 0077. Count charset padding and keep the supported form encodings

Date: 2026-12-19. Pull request: #2318. Issues: #2285 and #2287.

## What was chosen
Retain the 64-byte limit on the supplied label. For an overlong label the resolver reads the stored byte count and returns nil before trimming, case folding or looking up the label. The form returns 415.

Keep Amber's existing subset of the [WHATWG names and labels](https://encoding.spec.whatwg.org/#names-and-labels). Of 228 labels for 40 encodings, 215 resolve to 36 encodings. Amber excludes all 13 labels for the following four encodings.

| Encoding | Excluded labels |
|---|---|
| `replacement` | `csiso2022kr`, `hz-gb-2312`, `iso-2022-cn`, `iso-2022-cn-ext`, `iso-2022-kr`, `replacement` |
| `x-user-defined` | `x-user-defined` |
| `windows-1255` | `cp1255`, `windows-1255`, `x-cp1255` |
| `windows-1258` | `cp1258`, `windows-1258`, `x-cp1258` |

## Why
The longest alias in the [WHATWG table](https://encoding.spec.whatwg.org/encodings.json) is `cseucpkdfmtjapanese` (19 bytes, EUC-JP). The cap gives unknown labels the same outcome as lookup, and bounds the work of normalization. A real alias padded beyond 64 bytes is a deviation. [Get an encoding](https://encoding.spec.whatwg.org/#concept-encoding-get) strips surrounding ASCII whitespace first and would find UTF-8.

[The original form policy](https://github.com/amberframework/amber/pull/1460) excluded `replacement` and `x-user-defined` and avoided losing a final letter buffered by the old glibc converter for the two Windows encodings. Amber kept the same accepted inputs when it switched to Mica. The exclusions belong to Amber's resolver.

## Evidence
The charset examples in `spec/amber/router/parsers/form_charset_spec.cr` compute the longest label from the table and send it through the form pipeline. An unknown 64- or 65-byte label gets 415. With `utf-8`, 59 spaces give 200 and 60 give 415. A refusal leaves the action and decoder untouched.

The resolver examples check each supported label against its canonical name and each excluded label for nil. The form tests decode one label per supported encoding and exercise representative exclusions from each family through HTTP 415.

## Rejected
Trimming first would scan arbitrary padding before enforcing the lookup budget.

## What would change it
Revisit when a supported alias exceeds the cap or a bounded parser supplies a trimmed span directly. Expanding the supported set requires a separate compatibility decision and end-of-input decoding examples.
