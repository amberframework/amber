# 0028. Repeated file fields keep all parts until cleanup

Date: 2026-12-13. Issue: #1863.

Numbered 0016 until it was renumbered for #2020, since other records shared that number. Its old file name was `0016-repeated-file-uploads.md`.

## What was chosen
`params.files.get_all(field)` returns the files in arrival order. Hash indexing keeps returning the last file. A schema sees a single file as before and an array for repeated files, including names without brackets. Every file still counts toward the request budget. Request teardown handles every retained part.

## Why
[RFC 7578 section 4.3](https://www.rfc-editor.org/rfc/rfc7578.html#section-4.3) represents several files for a field as separate parts under one name. Deleting an earlier part during parsing loses the file for action code and schema reads.

## Evidence
`spec/amber/router/parsers/request_budget_spec.cr` compares the direct and cached parsers, checks actual tempfile contents, and counts live files before and after cleanup. `spec/amber/router/uploaded_files_spec.cr` exercises the first, second and third file individually.

## Rejected
- Requiring a bracket suffix would lose files from standard form submissions.
- Making every hash lookup return an array would break existing single-file actions.

## What would change it
A replacement for the single-file API would need a migration path for every caller that reads, moves or retains one upload.

For an ordinary field containing both text and files, the schema returns the
files in arrival order. Text still counts toward the part and value limits,
including text received after the last file. A single bracketed segment such
as `[doc]` keeps its literal key when the second file arrives.
