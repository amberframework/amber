# 0019. Defects found more than once become named, enforced review rules

Date: 2026-12-15. Pull request: to be numbered when opened. Issue: None (the project lead's instruction of 2026-12-15 to record each defect pattern of the RFC conformance push so planning and review catch it).

## What was chosen
Nineteen defect patterns from the RFC conformance push (December 2026) are rules in
`docs/contributing/review_rules.yml` at rules version 9, each `enforced_from: enforced` and,
except `amber-review/review-stays-in-scope` and `amber-review/citations-match-head`, judged only
on lines a pull request adds or changes. `docs/contributing/defect-patterns.md` holds each
pattern's correct behavior, the RFC or Crystal fact behind it, two real cases and its check.
Seven rules carry a `line_regex` the pre-review scan runs; one (`amber-review/citations-match-head`)
is a `ci` rule whose command is `scripts/contributing/bin/check_cited_lines.cr`; the rest are judged
by the reviewer from their examples.

## Why
Reviewers of the RFC push already counted these defects as MAJOR, one pull request at a time:
617 MAJOR headings across 64 review folders, many of them the same defect in a new place
(signed counts in 12 pull requests, partial error messages in 6, stale spec citations in 7,
requests outside Scope 52 times). A named rule lets the author find them in pre-review,
before a review round, and gives every review the same words for them.

## Evidence
`spec/scripts/contributing/review_rules_data_spec.cr` runs every `line_regex` pattern through
Perl (as the pre-review scan does) against its own examples: each finds its bad example and
passes its good one. It also fails when the page and the rule data name different patterns.
`spec/scripts/contributing/cited_lines_in_document_spec.cr` covers the citation checker's edges.
The checker found two stale citations in `docs/rfc-map.md` on v2-dev (`encoding_label.cr:24-76`
in a 74-line file, `parsers/json.cr:3-24` in a 19-line file).

## Rejected
- Adding the rules as `advisory` first: an advisory rule never changes a verdict, and these
  defects were already being graded MAJOR by hand; the `lines_judged` limit keeps existing code
  out of every new pull request's verdict.
- One page with no rules: a pattern nobody checks is a note, not a rule.
- Running the patterns with Crystal's `Regex` in the spec: crystal-alpha's default engine (Mica)
  has no lookaround, which three patterns use; Perl is what the pre-review scan runs.

## What would change it
A rule whose pattern scan flags more correct lines than defects over a release (its exceptions
then need rewriting, or it returns to `judgment`), or amber-lsp learning this file's `line_regex`
and `ci` kinds, which moves the scan out of the pre-review skill.
