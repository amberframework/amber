Head reviewed: 4a97fbcc0eb73529bfdabf024ecdee1a4a43dc6f
MAJOR: 0, MINOR: 5

Scope: `git diff 8ff6fd60a7..4a97fbcc0e -- src spec benchmarks/digitalocean/round28/harness benchmarks/digitalocean/round28/AC9/RESULTS.md benchmarks/digitalocean/round28/AC9/done_test.rb`, plus the session folders' structure and the raw files RESULTS.md cites.

## Rubric (crystal-conventions review-rubric.md)

All MAJOR items are n/a or pass for the diff:
- No shard.yml or configuration changes in this diff. (The pre-existing `ai_docs:` key in shard.yml is outside this PR.)
- No new `not_nil!` or silencing `.as`. The ones in request.cr:261 and controller_integration_simple.cr:142/144/178 predate this change; the `.as(IO)` calls in the spec only widen types.
- No Ruby-isms, no prints, and no `Log.setup`. The new class-level state is an `Atomic(Bool)`, and the list stays under `LEFTOVER_LOCK`.
- No bare rescue, and no `focus: true`. The new behavior ships with specs.
- `crystal tool format --check` passes on all 10 changed Crystal files (m4-mini-01).

Toolchain note: per the brief, the specs ran with `crystal` (agent-crystal 1.22.3 through Homebrew) on the mini. This review did not use `crystal-alpha`.

## What was run

- m4-mini-01 through cluster-pool, from the worktree root:
  - Command: `crystal spec spec/amber/router/request_path_allocation_spec.cr spec/amber/router/parsers/parameter_limits_one_past_spec.cr spec/amber/controller/respond_with_format_negotiation_spec.cr spec/amber/router`
  - Result: **698 examples, 0 failures, 1 error, 0 pending.**
  - The one error is `client_address_spec.cr:210`, a UNIX-socket spec that exceeds macOS's socket-path length in the pool's job folder. RESULTS.md names this known environment failure, and it is unrelated to this change.
- Differential probe `/Users/crimsonknight/.claude/jobs/10381772/tmp/review/probe2/accept_probe.cr`. It compares the old Accept code (`parse_accept_media_ranges` + `accepted_quality`) with the new code, copied side by side:
  - Crystal's `String#downcase` turns exactly one non-ASCII character into ASCII: U+212A KELVIN SIGN -> `k`. No offered type (`application/json|cbor|cose`) or `*/*` contains a `k`, so the old Unicode `downcase` and the new ASCII-only case-insensitive compare give the same answer for every header.
  - Fuzz: 200,000 headers, including Kelvin, NBSP and EM SPACE, and Kelvin substituted into offered types. **0 mismatches.**
- `done_test.rb ac9-202612041337 ac9-202612041338`: output matches the RESULTS.md table value for value. The regenerated `done_test.json`/`done_test.md` were byte-identical to the committed files and were restored with `git checkout`.
- Spot checks against the raw data (scripts `check2.rb`, `gc.rb`, `gc2.rb` in the review folder):
  - Recheck T0 P0 C256: 25.56/25.17 = 1.016, run by run 1.012. Matches.
  - Recheck T1 P1 C16: 67.67/62.97 = 1.075, run by run 1.054. Matches.
  - Collector check default heap: 60.70/57.13 = 1.0625, run by run 1.066. Matches (RESULTS shows 1.062).
  - Collector check 32 MiB heap: 55.65/53.01 = 1.050, run by run 1.031. Matches.
  - In-process `rounds.txt`: P0/P1/P2 ac9 ratios are 0.958/0.958/0.966, matching. base/r27 is 0.973/1.158/1.210 (RESULTS gives P0 as 0.972).
  - Cost: droplet hours 9.16/8.71/1.84/1.76/1.52 and costs summing to $1.98 match each `session.json`. Every `cleanup/doctl-after.txt` lists no droplets.
  - minecart on this machine hashes to the `tools.lock.json` `local_tools` sha256 (32f26045...).

## Review-1's six items

1. **Accept trims Unicode whitespace: RESOLVED.**
   - `trim_whitespace` (controller_integration_simple.cr:516) falls back to `String#strip` when any byte is >= 0x80.
   - The new spec (respond_with_format_negotiation_spec.cr:97) does contain U+00A0 and U+2003 (checked by hex dump).
   - The probe above shows equivalence, including the Unicode `downcase` question.
2. **`normalize_content_type` and non-ASCII uppercase: RESOLVED in code** (parser.cr:214-221).
   - The function now lowercases whenever any byte is >= 0x80, which matches `split(';').first.strip.downcase` for every input.
   - The spec review-1 suggested (`"application/Key"` with the Kelvin sign) was not added. See new finding 5.
3. **Spec for the fragment and the empty query in the pre-parse scan: RESOLVED.** request_path_allocation_spec.cr:39-50 runs `max_params = 1` over `/notes?a=1#b=2&c=3`, `/notes?#a=1&b=2`, `/notes?` and `/notes#a=1&b=2`, both before and after the URI is parsed. It would raise if the fragment were scanned.
4. **`install_shards` fails closed: RESOLVED** (round28.rb:255-287).
   - A bad commit now raises through `run!` on `shard.yml`.
   - The lock is tested with `git cat-file -e`.
   - A commit with dependencies but no lock raises.
   - A non-zero minecart exit raises.
   - Any runtime lock entry missing from `lib/` raises.
5. **minecart pinned by hash, and checksums recorded: RESOLVED.**
   - `verified_minecart` compares the real binary's sha256 with `tools.lock.json` `local_tools.minecart` and raises on a mismatch.
   - Each shard's `version` and `checksum` are recorded (seen in `ac9-202612041621/session/session.json`).
6. **Shell interpolation and concurrent installs: RESOLVED.**
   - minecart runs with `Open3.capture2e(..., chdir:)` and no shell.
   - The tar/ssh pipeline escapes the paths with `Shellwords.escape`, applied twice for the remote `tar -C`, which is correct.
   - Installs are serialized under `SHARDS_INSTALL_LOCK`.

## Checked and found equivalent (fresh pass)

- `read_bounded` (param_budget.cr:108-131):
  - Same cumulative `> cap` check.
  - 8,192 bytes takes the `IO::Memory` path intact.
  - `cap = 0` with an empty body returns `""` as before.
- `query_params` / `raw_query_bytes` (request.cr:75-85, 155-167): same bytes in both URI states. The empty-query skip is safe.
- `loose_email?` (text_formats.cr:23-33): each old condition maps one to one, and `dot_index` is absolute (domain_start + 1).
- `normalize_content_type`: an ASCII-only lowercase value is returned unchanged, which is what `downcase` would return. Any other value goes through `downcase`.
- `accept_parameters_quality`: a missing `=` gives 0.0, and the last `q` wins, both as before. `to_f?` runs on the same trimmed text.
- `retry_leftover_deletions` atomic flag: review-1's interleaving analysis still holds; the code is unchanged since.
- `FormScanner` stack buffer: 4,096 bytes, and it never escapes the frame.
- `done_test.rb` fails closed when a binary or an allocation value is missing, because it raises on nil.
- `run_cells.rb` records `server_env` per start. In `ac9-202612041621`, peak RSS (48.5 vs 24.2 MiB) confirms the setting took effect.

## New findings

### 1. MINOR: RESULTS.md names the wrong commit for the recheck, and does not say which source the main table measured
benchmarks/digitalocean/round28/AC9/RESULTS.md:94 (also :68 and the collector-check section at :98).

Data:
- Line 94 says the recheck ran "`r27` against `ac9` at 1c420a838". `ac9-202612041531/session/session.json` records `binaries.ac9.commit = 2dd215f3b5b22c37590d89607383645c82dd3d41`.
- `git diff --stat 2dd215f3b 4a97fbcc0 -- src` is empty, so the recheck measured the PR head's source.
- The collector check (`ac9-202612041621`) ran 6e846f598, also the head's source, and RESULTS.md names no commit for it.
- The main same-droplet table (sessions 1337/1338) did measure 1c420a838. Its source differs from the head in `controller_integration_simple.cr` and `parser.cr` (review-1's fixes add a `bytes.any?` scan per Accept range and parameter).
- Sessions 1337/1338 also ran the earlier `install_shards`, without the minecart hash check. Their `session.json` records `minecart_version` and versions only, with no checksums. The "Harness changes" section reads as if every session used the fail-closed install.

Fix:
- Correct line 94 to `2dd215f3b`.
- Name `6e846f598` for the collector check.
- Add one sentence:
  - The 8-cell table measured 1c420a838, which predates review-1's Accept and Content-Type fixes.
  - The recheck and the collector check measured source identical to the head.
  - The hash-checked install applies from session 1531 on.

### 2. MINOR: the "MB allocated between collections" figures do not match `gc.tsv` in MB
RESULTS.md:104-105, :21 and :127.

Data: per run, (Δ`total_bytes`) / (Δ`gc_no`) over the run's `gc.tsv`, median over the runs (`gc.rb`):

| Cell | gc.tsv, MB (10^6 bytes) | RESULTS.md |
|---|---|---|
| 1621 T1 P1 C16, default heap, r27 / ac9 | 4.83 / 2.63 | 4.7 / 2.6 |
| 1621 T1 P1 C16, 32 MiB heap, r27 / ac9 | 32.84 / 29.51 | 32.1 / 28.8 |
| 1337 T0 P1 C16, ac9 / r27 | 4.20 / 2.46 | 4.1 / 2.4 |

- Every RESULTS value is about 2.4% below the MB value. That is consistent with dividing by 1,024,000: neither MB nor MiB (MiB would be 4.61 / 2.51 and 31.3 / 28.1).
- Line 21 says "4.8 MB" for Round 27 in the same cell where the table at line 104 says "4.7 MB". To a reader that looks like a contradiction.

Fix: recompute in one unit, either MB (4.8 / 2.6, 32.8 / 29.5, 4.2 / 2.5) or MiB, label it, and commit the few-line script that computes it next to `done_test.rb`.

### 3. MINOR: the collection-frequency claim understates the gc.tsv data, and two figures cite no source
RESULTS.md:126 ("AC9 collects 1.5 times as often per request as Round 27, and marks about 29% more per collection"); also :14.

Data: collections per 1,000 completed requests (Δ`gc_no` / `cpu.json` `completed_requests`, median over runs, `gc2.rb`):

| Session | r27 | ac9 | Ratio |
|---|---:|---:|---:|
| 1621 | 2.167 | 3.787 | 1.75 |
| 1338 | 2.147 | 3.777 | 1.76 |
| 1531 | 2.167 | 3.449 | 1.59 |

- No session gives 1.5.
- "29% more per collection" and "`GC_mark_from` 2.3 µs per request higher" name no file. Neither can be checked against the data the section cites.
- Minor: in-process P0 base/r27 computes to 0.9727 from `in-process-cpu/rounds.txt` (median 841.0 / 864.6). It should read 0.973, not 0.972.

Fix:
- State "1.6 to 1.75 times" and cite gc.tsv.
- Name the profile files that give 29% and 2.3 µs.
- Correct 0.972 to 0.973.

### 4. MINOR: a cell with `server_env` but no `env_tag` silently shares a name and result folder with its plain twin
benchmarks/digitalocean/round28/harness/round28.rb:482; remote/run_cells.rb:348.

Data:
- The cell name and `variant` include `env_tag` only if it is present. Nothing requires `env_tag` when `server_env` is set, and nothing checks cell names for duplicates.
- Example: a copy of `cells/AC9-heap.json` with `"env_tag"` removed from the heap32 cells. It produces two cells named `T1-Dold-P1-C16-R1002-r27` that write runs into the same folder. `analyze.rb` then mixes default-heap and 32 MiB runs in one cell with no error.
- Separately, `--setenv=#{key}=#{value}` is passed into the remote shell unescaped.

Fix:
- `raise "cell sets server_env without env_tag" if c["server_env"] && !c["env_tag"]`.
- After building the cell list, `raise` when `names.uniq.size != names.size`.
- `Shellwords.escape("--setenv=#{key}=#{value}")`.

### 5. MINOR: no spec pins the non-ASCII lowercasing that fixed review-1 item 2
spec/amber/router/request_path_allocation_spec.cr:82-90 (code at src/amber/schema/parser.cr:214-221).

Data:
- The new `ParserRegistry.get` spec covers only ASCII inputs (`"Application/JSON; charset=utf-8"`, `" application/cbor "`).
- If the `byte >= 0x80` arm were dropped, every spec would still pass, and the regression review-1 found would return: `"application/Key"` resolves to itself instead of `"application/key"`.

Fix:
- Register a type such as `"application/vnd.öbb+json"` in the spec.
- Assert that `registry.get("application/vnd.Öbb+json")` and a Kelvin-sign variant of a registered type both resolve to it.
