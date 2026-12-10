# 0004. Request-path allocation ceilings are the measured bytes per call plus about 25 percent, read from GC.stats

Date: 2026-12-10. Pull request: #1695. Issue: #1694.

## What was chosen
Specs in `spec/amber/allocation_ceilings/` hold the router's match, the multipart parser and a full request through the pipeline to a ceiling of bytes allocated per call. `expect_allocation_under` in `spec/support/helpers/allocation_helper.cr` measures with `GC.stats.total_bytes`, leaves out one warm-up call, averages over 64 calls (1,000 for paths under about 200 bytes) and fails the example at or above the ceiling. Each ceiling is the highest value measured plus 25 to 40 percent, rounded up to a multiple of 16 bytes or of 1 KiB, and the measured range sits in a comment beside it. An input one step past a limit gets its own ceiling, set the same way, rather than sharing the ceiling of the largest input accepted.

## Why
A parser that starts reading more than its limit allows, or a request path that gains an allocation per request, should fail a spec before it reaches an application. The RFCs these paths implement (RFC 9112 section 3, RFC 7578, RFC 9110 section 8.6) set no allocation figure, so the ceiling has to come from measurement. A quarter or more on top of the highest reading absorbs the collector's block-level counting, which moved readings by up to 8 percent on paths over 1 KiB and by up to 22 percent on the 89-to-109-byte refusal, and still catches a path that grows by about half.

## Evidence
- 50 runs of the compiled specs on an Apple M-series Mac with crystal-alpha 1.22.3-incremental-9 on 2026-12-10, each measurement written by `AMBER_ALLOCATION_RECORD`: paths over 1 KiB moved by at most 8 percent (multipart, three short fields: 6,262 to 6,754 bytes); the small paths moved more in relative terms (router match 187 to 199, the refused request line 89 to 109). The review of #1695 re-measured 25 runs on Crystal 1.22.3 and crystal-alpha and found the highest reading at 0.79 of its ceiling. Unverified on Linux until CI runs it.
- With every ceiling set to 1 byte, all 11 ceiling examples fail and name the path, the measurement and the ceiling.

## Rejected
- The amberframework/memory_budget shard: it has no release yet, so it cannot be pinned to a version and checked by hash, and Amber keeps its dependencies to Mica and Beryl.
- `GC.stats.heap_size` or resident memory: they measure what the collector kept, not what a request asked for, and move with every other spec in the run.
- Ceilings with no margin, or tight to the reading: one collector block more would fail the suite on an unchanged tree.

## What would change it
A ceiling failing on CI with no source change (the margin is too small for that platform), or memory_budget reaching a tagged release with a hash Amber can pin; either reopens how ceilings are set and measured.
