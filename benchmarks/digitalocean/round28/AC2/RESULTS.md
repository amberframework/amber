# AC2 results: route audit (`amber routes --check`)

Card AC2 of the Amber capacity program (vault `plans/amber-capacity-2026-12-03/PLAN.md`, section 5 and section 7 "AC2"). Session de70d49e, 2026-12-03. The raw files this page names (`environment.json`, `r1002_report.*`, `r10k_report.*`) are in a release archive: `/usr/bin/ruby ../harness/fetch_raw_results.rb` puts them back ([where the results live](../harness/README.md#where-the-results-live)).

## What was built

| Piece | Where |
|---|---|
| Route audit API | `src/amber/router/route_audit/` (`Amber::Router::RouteAudit::AuditRouteTable#perform` returns a `Report`) |
| Router facts (R0), each with a spec | `spec/amber/router/route_audit_spec.cr`, "Router resolution when two routes could match (R0)"; guide `docs/guides/routing.md`, "Which Route Wins" |
| Router fix found by the audit's property spec | `src/amber/router/engine/route_set.cr` `select_best_span` (glob tails) |
| CLI command | amberframework/amber_cli branch `feature/routes-check`: `amber routes --check [--json]` |
| Generated-app CI gate | `amber new` writes `spec/route_table_spec.cr` (pending until the app's Amber has the audit) |
| Round 27 table run | `benchmarks/digitalocean/round28/AC2/audit_round27_table.cr` |

## R0: how the default span router resolves two matching routes

1. Among all routes with the same verb that match a request, the one drawn first wins, whatever mix of fixed, `:param` and `*glob` segments. (Not "most specific wins"; not "static before parameter".)
2. A request constraint (a `constraint` block) is checked after the winner is chosen. A rejected request gets 404; there is no fallback to any later route.
3. A glob takes one or more whole segments. A route with two globs never matches; this keeps lookups linear in the request's segment count.
4. A tree position holds one glob. A later route that draws a glob with another name at the same position replaces the earlier glob's branch, dropping every route below it.
5. Routes that draw `:name` at the same position share one tree segment and its parameter rule: the first route's rule applies to all of them.
6. A path ending in a known response extension is also looked up without it (`Router#match`); this second lookup is outside the audit.

Rules 4 and 5 are surprising, so the audit reports both. Rule 1 means "ambiguous, order-independent" never happens in this router: every overlap has a defined winner. The audit therefore reports an overlap as `ambiguous_overlap` only when neither route is a narrower case of the other. The idiom of an earlier narrower route (`/pets/new` before `/pets/:id`) is silent.

## What the audit reports

Each finding names the file and line that drew the route, plus the other route involved.

- Errors (exit 1): `duplicate`, `shadowed` (by one earlier route or several together), `never_matches` (two globs, dropped by a later glob, or a parameter rule that accepts no segment).
- Warnings:
  - `may_be_shadowed`: a rule the audit cannot compare, or a custom rule none of its probes pass.
  - `ambiguous_overlap`.
  - `redundant_verb`: an explicit HEAD or OPTIONS route that repeats a companion.
  - `ignored_constraint` and `inherited_constraint`: rule 5.
  - Any unreachable part of a route whose other optional expansions still answer.
- Also: the node count and approximate build bytes.

**Method.** Each path is read back from the router's real tree. It is treated as a small automaton over segment symbols:
- the table's words, and `OneOf` values;
- concrete sample segments: for each answer the involved character runs can give, one per length band, drawn from every class set that gives that answer and differing from the table's words;
- for custom rules, everyday probe words (numbers, words, dates, UUIDs) that pass them;
- one symbol per other rule;
- `{any}`.

An empty search (no request at all) first checks each path's own rules: a path none of whose requests exist is a `never_matches` error. Then two searches settle each path:
- No path of this route is reachable, provably (every request it can match is matched by earlier paths): an **error**.
- Reachable, provably (a concrete request that it matches and no earlier path can match): **silent**.
- Neither proof holds: `may_be_shadowed`.

## Validation

- Specs: `spec/amber/router/route_audit_spec.cr` and `route_audit_support_spec.cr`.
  - Router: 611 examples pass, including the R0 facts, one fixture with each finding, and the direct specs of the new public methods.
  - Whole suite on m4-mini-02 (crystal-alpha 1.22.3-incremental-8_2), head a0072295: 3,315 examples, 0 failures, 8 errors. All 8 are UNIX-socket specs that hit the 103-byte socket-path limit in the pool's long folder path; they pass in a normal checkout (47 examples, 0 failures). Log: vault `spec_runs/amber_full_suite_m4-mini-02_a0072295.log`.
- Property spec: random tables of 2 to 7 routes, checked against the router on 10,000 or more requests each.
  - Rules: four presets, length variants, a run with `@`, slug, one-of, custom; optional `( )` parts.
  - Requests: every path of up to three segments over 21 words, random longer paths, and route-shaped requests.
  - 300 tables in CI. 3,000 tables pass locally.
- Independent fuzzers from the review agents compare against a brute-force first-drawn reference that includes glob replacement.
  - Router: 0 match or capture mismatches over 3,000+ tables.
  - Audit: 0 errors on reachable routes over 4,800 tables (12 seeds × 400) at review 3, and over 12,000 tables (8 seeds × 1,500) after review 4. After review 4 the fuzzer retries each route it calls silent but did not reach with a wider word list (`ABC`, four-segment requests); every one was reached.
- Four independent reviews.
  - Reviews 1 to 3 found 3, then 5, then 1 (Amber) plus 2 (CLI) MAJOR defects, all fixed. The commit messages list them.
  - Review 4 found 3 (Amber) plus 1 (CLI) MAJOR defects, all fixed: a sampler that tried one class set per answer (a false shadowed error); silence for routes whose own rule accepts no segment; glob lookups up to 40 times slower than v2-dev on long requests; and CLI file errors that exited 1 instead of 2.
  - Review 5 found 1 (Amber) plus 2 (CLI) MAJOR defects, all fixed:
    - glob lookups that walked back from the 16th tail start for each deeper route length;
    - a compiler stopped by a signal exiting 1;
    - app output while loading mixing into `--json` output.
  - Review 6 found 1 (Amber) MAJOR defect, fixed: each route length below a glob read its own tail of the request again, so cost grew with the number of lengths times the request's bytes (1,320 µs against v2-dev's 8 µs on an 80 KB request); the documents claimed otherwise.
  - Review 7 found 1 (Amber) MAJOR defect, fixed: a parameter rule below a glob was asked again for each route length, re-reading long segments (`:alpha`, 40 lengths, 80 KB: 1,016 µs against v2-dev's 8.8 µs).
  - Review 8 verdict: see the PR.

## Runs

| Table | Routes | Tree nodes | Build bytes (approx.) | Audit time | Findings |
|---|---|---|---|---|---|
| Round 27 (R1002): 1,000 `GET /bench/filler/N/:id` + 2 POST | 1,002 | 3,009 | about 2.2 MB | 13.2 ms | 0 errors, 0 warnings |
| R10k (same shape) | 10,002 | 30,009 | about 22 MB | 96.5 ms | 0 errors, 0 warnings |
| `amber new` (pg default) | 2 (6 with companions) | 12 | about 5 KB | — | 0 errors, 0 warnings |
| `amber new -d sqlite` | 2 (6) | 12 | about 5 KB | — | 0 errors, 0 warnings |
| `amber new --type game` (GK6 branch generator, relay app) | 5 (15) | 30 | about 18 KB | — | **1 error** |
| default app + a duplicate `/` + an API route below the `/*` catch-all | 4 (12) | 24 | about 24 KB | — | 2 errors (duplicate, shadowed), `--check` exits 1, generated spec fails |
| default app that raises while loading | — | — | — | — | `--check` exits 2 (could not run) |

The audit times in the table were measured on the laptop with a `--release` build, after review 4: every route now gets a witness search, which roughly tripled them. Every generated-app check ran on m4-mini-02: the CLI built the app's audit program in 5 to 10 seconds, using the incremental compiler. Raw outputs are in vault `reports/amber-capacity-2026-12-03/AC2/` (`r1002_report.*`, `r10k_report.*`, `e2e_generated_apps/`, `environment.json`).

## Findings

1. **Router bug, fixed.**
   - The span router chose the first-drawn route below a glob before checking it against the request, so `get "/*h/b"` hid `get "/*h/b/a"` from `/x/b/a`.
   - A route drawn n segments below a glob can only match the request's last n segments. The router tries those lengths in the order their routes were drawn.
   - It walks back from the request's end once and keeps the segments it finds. Each length is matched against the kept segments, and is dropped at the first segment, counted from the end, that none of its routes takes, by fixed word or by parameter rule. The first 64 segments are kept on the stack. Each rule's answer on each segment is kept as a bit, so a rule judges a segment once, for up to 16 distinct rules below the glob and 512 answers.
   - Two shortcuts: when every route below a glob ends at it (the generated app's `/*`), the glob takes the rest of the request directly; when they all have one length, the router walks back that tail once, drops it at a last segment none of them ends with, and matches the segments it kept (a tail deeper than 64 is matched forward from its start).
   - On m4-mini-02 (`--release`, five rounds against v2-dev, 333 cases, the median of each):
     - the `/*` catch-all: 32 ns (v2-dev: 31 ns);
     - a glob with a fixed tail: 51 to 53 ns (v2-dev: 44 to 45 ns), the price of checking the tail;
     - every other case but one shape: within 1.2 times v2-dev or faster, up to 26 times faster where v2-dev allocated thousands of bytes.
   - The one slower shape: short routes drawn before long ones below a glob, with a request only a long route could match.
     - v2-dev: 0.04 to 1.2 µs. This branch: 0.08 to 32 µs.
     - v2-dev skips the longer routes there, and that skip is the bug: in that shape it misses the long route when it does match.
   - Outside that shape, allocation is the same or less: 192 bytes for the catch-all, and 514 bytes instead of 908 for three routes of different depths below one glob.
   - In that shape this branch allocates more:
     - a custom rule copies each segment it is asked about (`regex asc miss`, 40 segments of 200 bytes: about 8,700 bytes against 383);
     - a match v2-dev misses allocates its parameters (`hit` rows: 1,520 to about 21,000 bytes against 383 to 384);
     - a request deeper than 64 segments allocates for the segments past them.
   - One row reads over 1.2 times outside that shape: `long_request` "glob tail var | 8k slashes mid", a one-route table, at 0.6 to 0.7 µs against v2-dev's 0.2 µs in all five rounds. That harness times 300 calls after one warm-up call; with 5,000 warm-up and 50,000 timed lookups, on the laptop, both sides read 0.29 to 0.31 µs and allocate 192 bytes (review 11; vault `router_glob_lookup/long_request_warmed_review11/`).
   - `sizeof(Route)` is 104.
   - Raw outputs: vault `router_glob_lookup/final_9363a184_m4-mini-02/`, with `compare.rb`, which lists every case over 1.2 times v2-dev.
2. **Generated game relay (GK6 branch):**
   - `get "/quest_game/"` and `get "/quest_game"` are the same route to the router, which ignores trailing slashes. `GameController#bare_path` is never reached.
   - This is for card GK6, which owns that generator.
3. **The Round 27 table has nothing to prune.** Its 1,000 filler routes are distinct and all reachable, so AC1's R-pruned cell equals R1002 for that table, and prediction H5 (pruning saves memory in proportion to the routes removed) cannot be tested on it.
   - Recommendation for AC1: build R-pruned as R1002 plus a known set of dead routes (for example 1,000 duplicates or shadowed routes), and measure the drop from removing them.
   - The audit numbers give a first data point: the tree costs about 2.2 KB and 3 nodes per filler route, and both scale linearly to 10k (about 22 MB, 30,009 nodes).
4. **`benchmarks/router_micro.cr`** draws its 5% glob routes as `/assets/vN/*pathI` with a different glob name on each route. By rule 4, each one replaces the previous at the same position, so most of them are dropped. Its glob numbers measure a smaller table than intended; a follow-up should give them one glob name.

## Predictions against results

- **H5 (route pruning):** not testable on the Round 27 table (finding 3). Measured instead: the build cost per route (above).
- **Hypothesis in section 5** (lookup cost grows with the request's segment count, not with the route count): consistent with the router's structure (hash lookup per fixed segment). AC1's R1002/R10k cells measure it.

## Paper trail

| Item | Where |
|---|---|
| environment.json | `benchmarks/digitalocean/round28/AC2/environment.json` (laptop; static analysis, no droplets) |
| Raw outputs | `r1002_report.*`, `r10k_report.*` here; generated-app logs in the vault |
| Reproduce | `crystal-alpha build --release benchmarks/digitalocean/round28/AC2/audit_round27_table.cr -o audit && ./audit --json=r1002.json` |
| Review files | PR descriptions name each review's head SHA and verdict |
| Droplets | none created: this card is static analysis |
| Decision log | vault `decision_log.md` |
