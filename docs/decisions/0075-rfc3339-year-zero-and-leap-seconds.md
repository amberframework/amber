# 0075. Preserve four-digit UTC years and refuse leap seconds

Date: 2026-12-19. Issue: #2286.

## What was chosen
TypeCoercion accepts RFC 3339 strings from year 0000 through 9999, including after offset conversion. Second 60 and second 61 return nil. For example, the coercion diagnostic for a field named `at` is `Cannot coerce at from String (2016-12-31T23:59:60Z) to Time`.

## Why
[RFC 3339 §§5.6–5.7](https://www.rfc-editor.org/rfc/rfc3339.html#section-5.6) gives years four digits and permits an inserted second. Crystal Time starts at 0001 and represents seconds 00 through 59. A Gregorian cycle repeats every 400 years. Parsing 0000 and 0001 as 0400 and 0401 lets the existing calendar parser check leap day and apply the offset before we restore the century in the output string. An offset that lands in 0399 would take the real date below 0000. The upper endpoint still uses Crystal's own range check.

## Evidence
The clock boundary examples in `spec/amber/schema/type_coercion_spec.cr` compare UTC strings byte for byte, including both offset directions across New Year, a 29 February with nanoseconds, invalid dates and an actual leap second. The existing form-date and Unix-second examples cover their separate ranges.

## Rejected
Rounding a leap second to 59 or carrying it into the next minute aliases two instants. Mapping year zero to year one would lose February 29.

## What would change it
Revisit this choice when Crystal can represent the missing instants and round-trip them through its timestamp parser and formatter.
