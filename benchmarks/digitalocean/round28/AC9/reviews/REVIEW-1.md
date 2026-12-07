Head reviewed: 1c420a838 1c420a8381469fead9e8ea6f2dfcbf5995cc30ff
MAJOR: 0, MINOR: 6

Scope: fb5160d37 (source and specs) and 1c420a838 (benchmarks/digitalocean/round28/harness/round28.rb, `install_shards`).
Reviewed against the crystal-conventions review rubric. All rubric MAJOR items are n/a or pass: no shard.yml or config
changes, no `not_nil!`/silencing `.as`, no Ruby-isms or prints, the new class-level flag is an `Atomic` and the list stays
under `LEFTOVER_LOCK`, no bare rescue, behavior changes come with specs, and `crystal tool format --check` passes on all ten
changed Crystal files.

## What was run (Mac mini m4-mini-01, through cluster-pool)

- `crystal spec spec/amber/router/request_path_allocation_spec.cr spec/amber/router/parsers/parameter_limits_one_past_spec.cr spec/amber/controller/respond_with_format_negotiation_spec.cr`
  (Crystal 1.22.3): 79 examples, 0 failures, 0 errors, 0 pending.
- Differential probe `/Users/crimsonknight/.claude/jobs/10381772/tmp/review/probe.cr` (old and new code copied side by side):
  - `read_bounded`: 17 body sizes (0 through 30,000, including 8,191 / 8,192 / 8,193 / 16,384 / 16,385) x 16 limits
    (0 through 1 GiB, including 8,191 / 8,192 / 8,193) x 20 random short-read patterns: 0 mismatches; old, new and the
    expected answer agree, so the limit fires for exactly the same inputs.
  - `loose_email?`: 500,000 generated strings plus invalid UTF-8 cases: 0 mismatches.
  - Accept quality per offered type: 200,000 generated headers. With ASCII-only whitespace: 0 real mismatches (the only
    reported ones are `q=nan`, where both sides return NaN and NaN != NaN). With Unicode whitespace in the header: 2,878
    mismatches (finding 1).
  - `normalize_content_type`: 200,000 generated values. ASCII-only: 0 mismatches. With non-ASCII letters: 54,986 mismatches
    (finding 2).
- `/Users/crimsonknight/.claude/jobs/10381772/tmp/review/http_probe.cr`: Crystal's own `HTTP::Request.from_io` accepts
  `Accept: application/json ` and `Content-Type: application/Key` (Kelvin sign) unchanged, so both findings are
  reachable from a real request.

## Checked and found equivalent

- `HTTP::Request#query_params` / `raw_query_bytes` (src/amber/router/request.cr:76-86, 155-167): same bytes as before in both
  states (target slice before the URI is parsed, `query || ""` after), fragment excluded. Skipping an empty query is
  equivalent: a `FormScanner` over zero bytes yields no pair and admits nothing, and every `max_form_body_bytes` is
  validated to 1..1 GiB, so the empty read never raised. The only side effect skipped is the lazy creation of
  `param_budget`, which the body parse later creates the same way.
- `FormScanner#each_pair` stack buffer (form_scanner.cr:29-31): the slice never escapes; pairs are copied out of
  `@raw_key` / `@raw_value` before they are yielded.
- `ParamBudget#read_bounded` (param_budget.cr:108-131): exact, see probe. 8,192 bytes takes the `IO::Memory` path and
  returns intact; limits below 8,192 raise on the same cumulative count.
- `loose_email?` (text_formats.cr:23-33): exact, see probe.
- `retry_leftover_deletions` / `remember_leftover` (file.cr:280-312): `set(true)` happens under the lock together with the
  append, and `set(false)` under the lock together with the swap. Any interleaving either sees `true` and swaps the
  appended path out, or reads `false` before the remembering thread's `set(true)`, in which case the path stays in the list
  with the flag set and the next request retries it. No update is lost. A failed retry re-enters `remember_leftover` and
  sets the flag again. When the list is full the flag is already set.

## Findings

### 1. MINOR: Accept parsing trims only ASCII whitespace; the old code trimmed Unicode whitespace
src/amber/schema/controller_integration_simple.cr:484 (media range) and :505 (the `q` name), `trim_ascii_whitespace` at :514.

The old code used `String#strip` (every `Char#whitespace?`: U+0085, U+00A0, U+1680, U+2000-U+200A, U+2028, U+2029, U+202F,
U+205F, U+3000). The new code trims only ASCII whitespace, so a range padded with Unicode whitespace no longer matches:

- `Accept: application/cbor ` picked CBOR before; it now falls through to JSON.
- `Accept: application/cbor; q=0, application/json`: before, `q=0` excluded CBOR and JSON was served. Now the parameter
  name is not read as `q`, CBOR keeps quality 1 and wins on the CBOR-over-JSON tie-break.

Crystal's HTTP parser passes these bytes through unchanged (http_probe.cr). This breaks the stated "same format for every
header" invariant. RFC 9110 OWS is only SP and HTAB, so the new behavior is arguably more correct, but it is a change.

Fix: either (a) keep equivalence by trimming with `Char#whitespace?` semantics (decode with `Char::Reader` at both ends when
a byte is >= 0x80; ASCII headers stay allocation-free), or (b) record SP/HTAB-only trimming as an intentional change in the
commit and doc comment and add a spec that pins it, for example `"application/cbor "` resolving to JSON.

### 2. MINOR: `normalize_content_type` skips lowercasing when the only uppercase letters are non-ASCII
src/amber/schema/parser.cr:214-220.

The early return lowercases only when an ASCII uppercase byte is present. With non-ASCII uppercase letters and no ASCII
ones, the value differs from `split(';').first.strip.downcase`:

- `"application/Key"` (Kelvin sign): old `"application/key"`, new `"application/Key"`.
- `"application/vnd.Öbb+json"`: old `"application/vnd.öbb+json"`, new unchanged.
- Also `İ`, `ǅ` and other non-ASCII uppercase letters.

The registry is keyed by this function on both registration and lookup, so an app-registered type that differs from the
request only in non-ASCII case (`vnd.Öbb` against `vnd.öbb`) or through the Kelvin sign used to match and now does not.
No default registration is affected.

Fix: lowercase when any byte is ASCII uppercase or >= 0x80:
`media_type.each_byte { |byte| return media_type.downcase if byte >= 0x80 || byte.unsafe_chr.ascii_uppercase? }`.
Add a spec with `"application/Key"`.

### 3. MINOR: no spec proves that the pre-parse limit scan excludes the fragment or skips an empty query
spec/amber/router/request_path_allocation_spec.cr:40-43.

"reads the same pairs as before, fragment excluded" checks only `query_params.to_s`, which comes from the stdlib parse
(`previous_def`). It runs with default limits, so it would still pass if `raw_query_bytes` scanned the fragment. Nothing
covers `"/notes?"` or `"/notes?#a=1&b=2"`, which now take the new skip branch.

Fix: with `max_params = 1`, assert that `HTTP::Request.new("GET", "/notes?a=1#b=2&c=3").query_params` (URI not parsed
first) succeeds and returns only `a`, and that `"/notes?#a=1&b=2"` and `"/notes?"` return empty params.

### 4. MINOR: `install_shards` does not fail closed
benchmarks/digitalocean/round28/harness/round28.rb:241-242 and 248-251.

- Any failure of `git show #{commit}:shard.lock` (a bad commit, a repo error, not only a missing file) is recorded as
  "no shard.lock" and the build goes ahead with no `lib/`.
- A commit with runtime dependencies in shard.yml but no shard.lock installs nothing, with no error.
- `installed` is filtered by `present`, so a locked runtime dependency that minecart did not place in `lib/` is silently
  dropped from the record. If `lib/` is empty, nothing is streamed and no error is raised.

Today the later compile would fail on the missing `require`, but the harness itself records a successful install.

Fix: test for the file with `git cat-file -e #{commit}:shard.lock` and raise on any other git error. Raise when shard.yml
at that commit has `dependencies:` and there is no lock. After the install, raise unless every non-development lock entry
is present in `lib/`.

### 5. MINOR: minecart is not version- and hash-checked, and the record omits the lock checksums
round28.rb:255-256.

The harness runs whichever `minecart` is on PATH and records only its `--version` text. The standing pin-and-verify rule
covers tools, and the compilers in this same harness are already checked against `LOCK` (`compiler_lock`). Also,
`installed` records name and version but not the lock's `checksum:` (sha256-v2), which is the value that proves what was
built.

Fix: add a minecart entry (version + sha256 of the binary) to the harness LOCK, compare it before installing (a mismatch
raises), and record `{version, checksum}` per shard taken from the lock.

### 6. MINOR: shell interpolation and concurrent installs
round28.rb:247 and 249, called from the per-binary `in_threads` at :323.

- `bash -c "cd #{dir} && minecart install ..."` and `tar -C #{dir}` interpolate a path built from `CLAUDE_JOB_DIR` without
  quoting, so a path with spaces or shell metacharacters breaks or misbehaves.
- Installs for different binaries run concurrently and share minecart's global cache, which risks a cache race between
  threads.

Fix: run minecart without a shell, `Open3.capture2e("minecart", "install", "--frozen", "--without-development", chdir: dir)`
(give `run!` a `chdir:` option), and `Shellwords.escape` the paths in the tar/ssh pipeline. Serialize the install step with
`$mutex` (installs are short) or give each thread its own cache directory.

## Notes (not defects)

- `media_range[slash_index] === '/'` relies on `Int#===(Char)`. It is correct, but `== '/'.ord` would read more plainly.
- `q=nan` yields NaN quality, which `quality > 0.0` skips. This behavior predates the change and is unchanged.
- The worktree has uncommitted benchmark files (AC9 trace and session directories) from another session. This review
  left them untouched.
