# Decision records

A decision record keeps the reason behind a choice next to the code, so the next person (or their agent) can see why it was made instead of re-arguing it or undoing it. The test of a good record: someone with only this repository reaches the same conclusion from it.

## When to write one

Write a record when a pull request makes a choice someone could reasonably question later:

- a limit or a default (a size cap, a timeout, a setting that is off until measured)
- a boundary that was undecided until now (the smallest or largest valid value of an input)
- a trade-off between speed, memory and safety
- an exception to a rule in `docs/contributing/review_rules.yml`
- a design that was chosen over a simpler-looking one

Link the record from the pull request's **Decision records** section.

## Where records live

- One file per decision in this folder: `docs/decisions/NNNN-short-title.md`, numbered in order (`0017-a-response-body-stops-at-its-content-length.md`). Each number names one record: take the number after the highest one on `v2-dev` and in the open pull requests, and `spec/amber/docs/decision_records_spec.cr` fails when two files share a number. Cite a record by its full file name.
- A record is never deleted. When a later decision replaces it, the new record says which one it replaces, and the old one gets a first line: `Replaced by NNNN.`
- A setting or list in a config file that a record governs carries a one-line comment naming the record.

## The shape

Copy this into a new file and fill every heading. Write "None" under a heading that has nothing.

```markdown
# NNNN. <The decision, stated as a sentence>

Date: YYYY-MM-DD. Pull request: #N. Issue: #N.

## What was chosen
<The choice, in one to three sentences, with the exact values.>

## Why
<The problem it solves and the reasoning, in a few sentences.>

## Evidence
<Measurements, failing specs, reports, links to CI runs. Each number with
how it was measured and where.>

## Rejected
- <Alternative>: <why it was not chosen.>

## What would change it
<The new evidence that would reopen this decision, stated so someone can
check for it (for example "request bodies over 8 MiB in more than 1% of
reported apps").>
```

## Rules for records

- State facts with their source. A number without how it was measured is labeled unverified.
- Keep a record to one decision. Two choices get two records.
- The repository is the source of truth: when a record and any other note disagree, the record wins until a newer record replaces it.
