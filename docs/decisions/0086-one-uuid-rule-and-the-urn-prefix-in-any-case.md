# 0086. One UUID rule, and the URN prefix in any letter case

Date: 2026-12-25.

## What was chosen

A typed `UUID` field, `format: "uuid"` and `Amber::Schema::Validator::Format` all call `Amber::Schema::TypeCoercion.parse_uuid?`. It accepts 32 hex digits, the 36-character hyphenated form, and `urn:uuid:` followed by the hyphenated form. The hex digits and the prefix may be in either case.

## Why

The validator accepted only the hyphenated form, so two checks of one value could answer differently. RFC 8141 section 3.1 compares the `urn` scheme and the namespace name without regard to case, so `URN:UUID:` names the same thing as `urn:uuid:`.

## Evidence

`spec/amber/schema/uuid_format_spec.cr` checks one table of accepted and refused spellings on all three paths, and walks 467 cases over `Amber::Schema::TypeCoercion::UUIDRule` covering all three paths, all 128 `urn:uuid:` prefix letter-case spellings, hex digit edges, length boundaries, hyphen positions, wrong characters and missing values.

## Rejected

- A validator that stays hyphenated-only and says so in its doc comment: an app would still get two answers for one value.
- The lowercase prefix only, as Crystal's `UUID.parse?` has it: it refuses a URN that RFC 8141 counts as equal.

## What would change it

Revisit if an application must accept only the hyphenated form; that is a `pattern:` on a `String` field today.
