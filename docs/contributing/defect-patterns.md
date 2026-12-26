# Defect patterns

These are the kinds of defect the RFC conformance work of December 2026 found more than once.
Each one is named, stated as the behavior that is correct, and backed by two real cases.
Each is also a rule in [`review_rules.yml`](review_rules.yml), so pre-review and code-review check it on every pull request.

How to use this page:

- Planning a change: read the patterns for the area you touch, and write their cases into your claim definition.
- Reviewing: the rule id after each pattern is what a finding cites.
- Found a new kind of defect twice? Add a section here and a rule there in one pull request.
  `spec/scripts/contributing/review_rules_data_spec.cr` fails until both name the same patterns.

A case marked v2-dev cites the code as it is on v2-dev now. A case linked to a commit cites the code at the head the review read, which later commits changed.

| Pattern | Rule | Checked by |
|---|---|---|
| [Stdlib parser version drift](#stdlib-parser-version-drift) | `amber-review/stdlib-parser-version-drift` | pattern scan + the CI compiler jobs on each side |
| [Narrow rescue for client errors](#narrow-rescue-for-client-errors) | `amber-review/narrow-rescue-for-client-errors` | review (a grep lists the candidates) |
| [Committed response is final](#committed-response-is-final) | `amber-review/committed-response-is-final` | review |
| [Close when framing fails](#close-when-framing-fails) | `amber-review/close-when-framing-fails` | review |
| [List fields use the list grammar](#list-fields-use-the-list-grammar) | `amber-review/list-fields-use-the-list-grammar` | pattern scan |
| [Bad part stays local](#bad-part-stays-local) | `amber-review/bad-part-stays-local` | review |
| [Store a copy of mutable input](#store-a-copy-of-mutable-input) | `amber-review/store-a-copy-of-mutable-input` | review |
| [Peer input has an allocation ceiling](#peer-input-has-an-allocation-ceiling) | `amber-review/peer-input-has-an-allocation-ceiling` | review + `expect_allocation_under` |
| [Spec waits on events](#spec-waits-on-events) | `amber-review/spec-waits-on-events` | pattern scan |
| [Review stays in scope](#review-stays-in-scope) | `amber-review/review-stays-in-scope` | review |
| [Unsigned smallest width](#unsigned-smallest-width) | `amber-review/unsigned-smallest-width` | pattern scan |
| [Exact error message asserted](#exact-error-message-asserted) | `amber-review/exact-error-message-asserted` | pattern scan |
| [Citations match head](#citations-match-head) | `amber-review/citations-match-head` | `check_cited_lines` in CI |
| [Spec can fail](#spec-can-fail) | `amber-review/spec-can-fail` | review + fail on parent |
| [Normalize once before decisions](#normalize-once-before-decisions) | `amber-review/normalize-once-before-decisions` | review |
| [State transition specs](#state-transition-specs) | `amber-review/state-transition-specs` | review |
| [JSON stays at the perimeter](#json-stays-at-the-perimeter) | `amber-review/json-stays-at-the-perimeter` | pattern scan |
| [Character class edges](#character-class-edges) | `amber-review/character-class-edges` | review |
| [Largest value through arithmetic](#largest-value-through-arithmetic) | `amber-review/largest-value-through-arithmetic` | review |
| [Absent is not an in-range value](#absent-is-not-an-in-range-value) | `amber-review/absent-is-not-an-in-range-value` | review (a grep lists the candidates) |
| [Partial requires compile alone](#partial-requires-compile-alone) | `amber-review/partial-requires-compile-alone` | review + a `--no-codegen` build of each partial-require program |

"Pattern scan" means the rule's `line_regex` runs over the lines a pull request adds (pre-review step 3).
"Review" means a reviewer judges the change against the rule's examples.

## Stdlib parser version drift

**Rule:** behavior that rests on how Crystal's stdlib parses input is proven by specs that run on every supported compiler. Each side of a `compare_versions(Crystal::VERSION, ...)` branch has its own spec.

**Why:** stdlib parsers change between releases. Crystal 1.22.1's `HTTP.parse_header` skips a leading VT, FF or CR in a field value; 1.22.3 refuses it. A spec run on one compiler passes a change that breaks the other.

**Seen in:**
- #1883 / #1887: `Content-Length: \v1` parsed as 1 on Crystal 1.22.1 and as a 400 on crystal-alpha. Fixed by `refused_line` in `src/amber/server/request_head_io.cr:182` (v2-dev).
- #1964: the trailer-at-limit ceiling held on the current reader and failed on the backported one ([`spec/amber/allocation_ceilings/chunked_body_allocation_spec.cr:23`](https://github.com/amberframework/amber/blob/954bf7082748c77a84fccca9639421ebfda99794/spec/amber/allocation_ceilings/chunked_body_allocation_spec.cr#L23)).

**How to check:** the pattern scan flags each added `compare_versions(Crystal::VERSION`. Each CI compiler job compiles the side its Crystal version falls on: `Crystal 1.20.0` (the floor in `shard.yml`), `Crystal 1.22.1` and `crystal-alpha` 1.22.3. A split at 1.22.0 puts 1.20.0 alone on the older side; a split at 1.22.3 puts crystal-alpha alone on the newer side. Name a spec for each side under Testing, in a file the jobs on that side run.

## Narrow rescue for client errors

**Rule:** only the conversion of client input is rescued into a client error. The rescue names the conversion's error class and wraps that call alone. I/O failures and programming errors propagate as server errors.

**Why:** RFC 9110 section 15.5 says a 4xx means the client erred; section 15.6 says a 5xx means the server did. A broad rescue blames the client for the server's fault and hides it from the logs. The reverse, a bad client value raised as a plain `Exception`, fails the whole request with a 500.

**Seen in:**
- #1957, fixed by #1991: every `ArgumentError` during the head read became 400. Now `src/amber/server/request_head_io.cr:66` re-raises a read failure (v2-dev).
- #1905: a date with an out-of-range zone offset escaped as an exception and failed the whole upload ([`src/amber/router/parsers/multipart/part.cr:68`](https://github.com/amberframework/amber/blob/61673deb28ba9a4f6673d7f0f3402f099da76900/src/amber/router/parsers/multipart/part.cr#L68)).

**How to check:** in the request-handling code (server, HTTP/2, router, pipes, schema, WebSockets, controllers), the reviewer reads each added broad rescue; `git diff -U0 "$BASE" HEAD | grep -nE '^\+\s*rescue( \w+)?( : (::)?(ArgumentError|Exception))?\s*$'` lists them. A rescue that cleans up and re-raises, or reports a server error, is correct. Prefer the `?` conversions (`to_u32?`). A spec stubs a non-client failure and asserts it is not a 4xx.

## Committed response is final

**Rule:** once a response's head is written, its status, framing fields and owner do not change, and body bytes past a committed `Content-Length` are refused.

**Why:** RFC 9112 sections 6.3 and 9.3 frame a message by its head. Bytes past the declared length are read as the next response on a kept-alive connection (RFC 9110 section 8.6).

**Seen in:**
- #1962, fixed by #1973: extra bytes were sent raw. Now `src/amber/server/slot_output.cr:206` raises `ResponseLengthExceeded` (v2-dev, decision 0017).
- #1883: a header change after commit changed the framing of a fixed-length response ([`src/amber/server/slot_output.cr:120`](https://github.com/amberframework/amber/blob/fe55cebdbe428351cfb6f593c71ab196c34822a1/src/amber/server/slot_output.cr#L120)), and a reset could reopen a committed response.

**How to check:** a spec commits the head, then changes a header, resets, or writes one byte more, and asserts the exact wire bytes and that the connection closes.

## Close when framing fails

**Rule:** when a write fails part way, a body is left unread, or the length cannot be known, the connection is closed and never reused.

**Why:** RFC 9112 sections 6.3 and 9.3: after a framing failure the next bytes are not the start of a message. Reusing the connection lets a request hide behind another.

**Seen in:**
- #1635: a failed body read left the connection open for the next request (decision `0005-a-failed-body-stays-failed.md`).
- #1883: a partial body write left the connection reusable ([`src/amber/server/slot_response.cr:267`](https://github.com/amberframework/amber/blob/ec08902cfe011521f5bc646b0c5738f2e082ec91/src/amber/server/slot_response.cr#L267)), and a buffered response advertised keep-alive over an unread body ([`src/amber/server/request_loop.cr:149`](https://github.com/amberframework/amber/blob/47585847f60286e36d7cc90aaf3f2532167bd326/src/amber/server/request_loop.cr#L149)).

**How to check:** a spec on one socket: the failure, then `Connection: close` and EOF on that same socket.

## List fields use the list grammar

**Rule:** a header that carries a list is parsed with the RFC 9110 list grammar: split on commas outside quoted strings, trim optional whitespace, check each name is a token.

**Why:** RFC 9110 sections 5.6.1, 5.6.2 and 5.6.4. A quoted parameter may hold a comma, and a token cannot hold a space.

**Seen in:**
- #1963, fixed by #1974: `Transfer-Encoding: gzip, chunked` sent no last chunk. Now `transfer_coding_framing` in `src/amber/server/slot_response.cr:274` (v2-dev) reads the final coding.
- #1992 and #1993 (open): `chunked;x="a,b"` is split into two codings, and `gzip chunked` is taken as one coding name.

**How to check:** the pattern scan flags an added `.split(",")` or `.split(',')`. A `#token` field (no quoted strings in its grammar) may split on commas when it trims, drops empty elements, checks each token and names its grammar in a comment. Specs send a quoted comma, a space inside a name, and empty elements.

## Bad part stays local

**Rule:** a malformed optional part fails alone. A bad date parameter, an unknown attribute or one bad part header becomes nil or a per-field error; the rest of the request goes on.

**Why:** RFC 6266 section 4.3 and RFC 7578 section 4.2 say unrecognized disposition parameters are ignored; RFC 6265 section 5.2 says the same of cookie attributes.

**Seen in:**
- #1905: a bad `modification-date` failed a whole multipart upload ([`src/amber/router/parsers/multipart/part.cr:68-70`](https://github.com/amberframework/amber/blob/61673deb28ba9a4f6673d7f0f3402f099da76900/src/amber/router/parsers/multipart/part.cr#L68-L70)).
- #1901: a trailing text part discarded repeated files on the direct schema path ([`src/amber/schema/parsers/multipart_parser.cr:176`](https://github.com/amberframework/amber/blob/9473716aeea88094fe51ef293528a14daa41cc9e/src/amber/schema/parsers/multipart_parser.cr#L176)).

**How to check:** a spec sends one bad optional value among valid parts and asserts the other parts arrive unchanged.

## Store a copy of mutable input

**Rule:** state validated from a caller's mutable object is kept as a copy. Two views of the same data stay consistent.

**Why:** in Crystal, classes such as `HTTP::Cookie`, `HTTP::Headers`, `Array`, `Hash` and `Bytes` are passed by reference. If the store keeps the caller's object, a later change through the caller's variable skips every check.

**Seen in:**
- #1895: `Store#[]=` now queues its own copy of the cookie (`src/amber/router/cookies/store.cr:126`, v2-dev).
- #1901: hash mutations and the ordered upload list gave different answers ([`src/amber/schema/parsers/query_parser.cr:129-132`](https://github.com/amberframework/amber/blob/9473716aeea88094fe51ef293528a14daa41cc9e/src/amber/schema/parsers/query_parser.cr#L129-L132)).

**How to check:** a spec changes the caller's object after the call and asserts the written output is unchanged.

## Peer input has an allocation ceiling

**Rule:** every reader of peer-controlled bytes has a byte limit and a measured allocation ceiling at the limit and one past it, on every reader variant.

**Why:** the peer decides how many bytes arrive. Only a measured ceiling shows the limit holds where the bytes are buffered (decision `0004-allocation-ceilings-are-measured-plus-a-quarter.md`).

**Seen in:**
- #1964: six chunked-body ceilings, one of which failed on the backported reader ([`spec/amber/allocation_ceilings/chunked_body_allocation_spec.cr:23`](https://github.com/amberframework/amber/blob/954bf7082748c77a84fccca9639421ebfda99794/spec/amber/allocation_ceilings/chunked_body_allocation_spec.cr#L23)).
- #1952: the fallback request-line reader had no strict byte ceiling ([`src/amber/server/request_loop.cr:302`](https://github.com/amberframework/amber/blob/4fcbf6c43b80d20dbedf65a4e318e2093d62827f/src/amber/server/request_loop.cr#L302)).

**How to check:** `expect_allocation_under` from `spec/support/helpers/allocation_helper.cr`, one example per reader variant. `amber-review/unbounded-collection` covers collections that grow.

## Spec waits on events

**Rule:** a spec waits on the event it checks, with a bounded timeout that fails with a message. Any wall-clock bound has at least twice the time the spec waits.

**Why:** a loaded CI runner delays fibers by more than a few milliseconds. A wait with no timeout hangs the suite instead of failing one example (`spec/support/example_deadline.cr` is the last guard).

**Seen in:**
- #1968: a 450 ms wait against a 500 ms bound failed on macOS ([`spec/amber/http2/websocket_over_http2_spec.cr:1067`](https://github.com/amberframework/amber/blob/8243fcbb6d60cebe5a3c7d2df72af4875cbe8527/spec/amber/http2/websocket_over_http2_spec.cr#L1067)).
- #1972: two HTTP/2 specs waited on fiber scheduling with a deadline and failed on loaded Linux runners ([`spec/amber/http2/reading_beside_inline_tunnel_spec.cr:531`](https://github.com/amberframework/amber/blob/8243fcbb6d60cebe5a3c7d2df72af4875cbe8527/spec/amber/http2/reading_beside_inline_tunnel_spec.cr#L531), [`spec/amber/http2/direct_send_race_spec.cr:410-427`](https://github.com/amberframework/amber/blob/8243fcbb6d60cebe5a3c7d2df72af4875cbe8527/spec/amber/http2/direct_send_race_spec.cr#L410-L427)).

**How to check:** the pattern scan flags an added `.should be < N.milliseconds` or `.seconds`. Use `select ... when timeout(...)` with `fail "..."`.

## Review stays in scope

**Rule:** a review grades the claim definition and the pull request's Scope rows. A request outside them becomes a follow-up issue, not a MAJOR.

**Why:** when each round adds new requests, a pull request never converges. A real finding outside Scope deserves its own issue with its own definition.

**Seen in:**
- #1883: 30 review files, with "Out of scope: move to a follow-up issue" counted as a MAJOR in several rounds. The RFC push had 52 such MAJORs across its pull requests.
- #1888: 32 review files on the contributor workflows, each round finding new Markdown edge cases outside the claim.

**How to check:** the review's "Follow-ups (outside Scope)" section lists each such request with its issue number. Regressions on lines the change touched stay in scope.

## Unsigned smallest width

**Rule:** a count, size, length or index is unsigned and as narrow as its bound allows, with specs at the largest value and one past it.

**Why:** the project lead's ruling of 2026-12-12 (crystal-conventions rubric item 14a). A signed type lets a never-negative value go negative without a word.

**Seen in:**
- #1952: a new fixture kept a nonnegative cursor in a signed integer ([`spec/amber/server/request_loop_spec.cr:698`](https://github.com/amberframework/amber/blob/81aca2c600e63790efee0658e6b900d89c270b17/spec/amber/server/request_loop_spec.cr#L698)).
- #1919: new byte counts kept signed types ([`src/amber/router/parsers/form_data.cr:151`](https://github.com/amberframework/amber/blob/3d35979771329f334558dc4311de1f69e9cc605a/src/amber/router/parsers/form_data.cr#L151)).

**How to check:** the pattern scan flags an added `*count|size|length|index|offset|bytes|total|depth|capacity : IntN`. A stdlib-fixed signature (`IO#read`) says so in a comment.

## Exact error message asserted

**Rule:** a refusal spec asserts the error message as well as the class.

**Why:** one error class covers many refusals. Without the message, a spec for one limit passes when another limit refused the input.

**Seen in:**
- #1939: twenty-one boundary assertions accepted partial error messages ([`spec/amber/http2/dual_protocol_server_spec.cr:1326`](https://github.com/amberframework/amber/blob/716db53a72c75172b2f470c7d7e095e48300e71c/spec/amber/http2/dual_protocol_server_spec.cr#L1326)).
- #1895: overflow boundary specs omitted the error message ([`spec/amber/router/cookies_spec.cr:237`](https://github.com/amberframework/amber/blob/fe7b3c4adc065836ad165aebc6db4082cb6c2b1d/spec/amber/router/cookies_spec.cr#L237)).

**How to check:** the pattern scan flags an added `expect_raises(SomeError)` with no message. `amber-review/specific-error-asserted` covers `expect_raises(Exception)`.

## Citations match head

**Rule:** every `path:line` that a pull request description or a doc cites exists at the head commit.

**Why:** a merge from v2-dev shifts lines. A boundary table that cites the wrong example proves nothing.

**Seen in:**
- #1894: the Boundaries table, Testing paragraph and `docs/rfc-map.md` cited spec lines from the previous commit.
- #1928: Scope rows, Testing and Boundaries cited spec lines that had moved ([`spec/amber/mailer/smtp_adapter_spec.cr:261`](https://github.com/amberframework/amber/blob/9e51112bcfd6e9bf28f1d38d76cc0d8c04949e0a/spec/amber/mailer/smtp_adapter_spec.cr#L261)). The RFC map cited lines 24 through 76 of `encoding_label.cr` when the file had only 74 lines.

**How to check:** CI builds the checker from the pull request’s `v2-dev` base and checks the description and changed Markdown under `docs/` against the head. Description edits run the check again. Authors can save the description to a file and run their own build of `check_cited_lines --root HEAD_DIRECTORY BODY_FILE` with any changed Markdown files after it. Document paths are relative to the current directory. Citations resolve inside the selected checkout, including through symbolic links.

## Spec can fail

**Rule:** each assertion can fail when the behavior it names breaks. The spec reaches the changed path and observes the outcome on the same connection, with the exact byte count.

**Why:** a spec that passes with the fix removed hides the regression it was written for.

**Seen in:**
- #1933: a follow-up GET could succeed on a replacement connection ([`spec/amber/http2/websocket_over_http2_spec.cr:920`](https://github.com/amberframework/amber/blob/0cf1a6148d079532d2b8cc0bf980c61d5e1fadc2/spec/amber/http2/websocket_over_http2_spec.cr#L920)).
- #1991: a "nothing written" assertion could not fail ([`spec/amber/server/request_head_io_spec.cr:86-91`](https://github.com/amberframework/amber/blob/bd39a84ed8a01041b77b62d2a05c6e96170a79a4/spec/amber/server/request_head_io_spec.cr#L86-L91)).

**How to check:** run the spec on the parent commit (`amber-review/new-tests-fail-on-parent`). Count connections or assert EOF.

## Normalize once before decisions

**Rule:** an input is normalized once, before any decision reads it, and every reader of the same field gives the same answer.

**Why:** RFC 9110 section 5.5 says field values exclude leading and trailing whitespace. A limit checked before trimming, or a trim kept in a local copy, gives one request two answers.

**Seen in:**
- #1904: field whitespace was normalized after `Content-Length` was evaluated ([`src/amber/server/request_loop.cr:81`](https://github.com/amberframework/amber/blob/c94363707dd5591c2b2d5e3feabee6952daa2d90/src/amber/server/request_loop.cr#L81); decision `0039-normalize-field-values-before-evaluation.md`).
- #1883: Host validation dropped padding only in its local copy ([`src/amber/router/constraints/host.cr:12-15`](https://github.com/amberframework/amber/blob/1a986d26e6d3e71a391e5f383623234605f1e720/src/amber/router/constraints/host.cr#L12-L15)).

**How to check:** a spec sends the padded or encoded form and asserts the same result from every reader (router, constraints, guards).

## State transition specs

**Rule:** a method that changes state in steps has specs before, at and after each transition, including what is held across it.

**Why:** the project lead's ruling of 2026-12-12 (crystal-conventions rubric item 14b). A spec that looks only at the final result misses a stale index or a field that was never replaced.

**Seen in:**
- #1895: a same-value cookie write kept the earlier attributes ([`src/amber/router/cookies/store.cr:93`](https://github.com/amberframework/amber/blob/fe7b3c4adc065836ad165aebc6db4082cb6c2b1d/src/amber/router/cookies/store.cr#L93)).
- #1919: the form refill loop had no spec for a read that decodes to zero bytes ([`src/amber/router/parsers/form_data.cr:140-147`](https://github.com/amberframework/amber/blob/4e13c3a3bf73383bbdb69fb0ede52ad03f91f2ac/src/amber/router/parsers/form_data.cr#L140-L147)).

**How to check:** list the transitions; write one example each: state before, the trigger, state after.

## JSON stays at the perimeter

**Rule:** JSON is parsed into `JSON::Serializable` types at the edge, and `JSON::Any` does not cross into the framework.

**Why:** the house rule for Amber V2 (crystal-conventions rule 4). `JSON::Any` defers every type check to the line that reads it.

**Seen in:**
- #1900: the new request reader exposed raw JSON across its public interface ([`src/amber/router/json_request_object.cr:13`](https://github.com/amberframework/amber/blob/4ba92f87099154b43f5d3061118b9119a595d656/src/amber/router/json_request_object.cr#L13)).
- #1908: new channel methods carried raw JSON through the application boundary ([`src/amber/websockets/channel.cr:173`](https://github.com/amberframework/amber/blob/eae958b4761fcea26103fe175a626d51e43d7c34/src/amber/websockets/channel.cr#L173)).

**How to check:** the pattern scan flags an added `JSON::Any` or `JSON.parse` outside `Amber::Schema`, the pub/sub adapters (both folders) and the WebSocket decoders, whose contracts are `JSON::Any` today (#2023 decides their future). A line elsewhere that carries one of those contracts names it in a comment.

## Character class edges

**Rule:** a text input's boundary specs cover the byte classes its grammar excludes: C0 controls and DEL, C1 controls, obs-text, invalid UTF-8 and NUL.

**Why:** RFC 9110 section 5.5 and RFC 5322 section 2.2 define fields by byte class. The edges sit at the class borders (0x1F and 0x20, 0x7E and 0x7F, 0x7F and 0x80).

**Seen in:**
- #1883: VT, FF and CR before a header value (`src/amber/server/request_head_io.cr:182`, v2-dev).
- #1926: C1 controls were refused in mail headers with no spec at that edge ([`src/amber/mailer/header_field.cr:88-92`](https://github.com/amberframework/amber/blob/3474d2e58ec584f0f5875d26a6b09d9ed677d73c/src/amber/mailer/header_field.cr#L88-L92)).

**How to check:** one accepted and one refused example at each class border, with the exact result.

## Largest value through arithmetic

**Rule:** the largest accepted value goes through the arithmetic that uses it. A setting is bounded where adding, multiplying or converting it would overflow or round.

**Why:** accepting a value does not prove it works. The edge has to run through the code path that uses it.

**Seen in:**
- #1939: the advertised maximum read timeout overflowed when a request started ([`src/amber/http2/client.cr:156`](https://github.com/amberframework/amber/blob/d2d9a6a8385dd0268eedf3ceec213c1629763898/src/amber/http2/client.cr#L156)).
- #1923: a timestamp at the year-1000 edge normalized to a year-0999 value ([`src/amber/schema/type_coercion.cr:271`](https://github.com/amberframework/amber/blob/f9d9a9513e57998209c55554be664c66fb17aa79/src/amber/schema/type_coercion.cr#L271)).

**How to check:** a spec runs the largest accepted value through the code that adds or converts it (`amber-review/boundary-largest-valid` covers the validation alone).

## Absent is not an in-range value

**Rule:** "no value" is kept apart from the values a field can legally hold: a nilable type, a flag or an enum, never a number the field can also carry. A sentinel is allowed only outside the legal range, when the code that reads the input refuses that value before it reaches the field.

**Why:** a sentinel inside the legal range makes the largest (or smallest) legal value behave as "absent". RFC 9110 section 8.6 allows any decimal `Content-Length`, so `UInt64::MAX` is a length a handler can commit, not a free marker.

**Seen in:**
- #2080, round 1: `UInt64::MAX` meant "no length frames the body", so a committed `content-length: 18446744073709551615` with a 5-byte body ended the stream with END_STREAM instead of a reset ([`src/amber/http2/stream_response.cr:388`](https://github.com/amberframework/amber/blob/5abb2169cd93e6a680ecb7fe60966e46f60cee27/src/amber/http2/stream_response.cr#L388)). The fix in #2080 keeps "no length" in a separate `@has_declared_length` flag.
- #1973: `declared_body_length` returned the same `UInt64::MAX` "no limit" for a missing `Content-Length`, a chunked body and a value too wide for `UInt64`, so an over-wide length was read as no length at all ([`src/amber/server/slot_output.cr:225`](https://github.com/amberframework/amber/blob/6ae82b660991dd4f907fe37a0b585f8daf236f91/src/amber/server/slot_output.cr#L225)).

**How to check:** `git diff -U0 "$BASE" HEAD -- src | grep -nE '^\+.*(::MAX|::MIN|= -1([^0-9]|$))'` lists the candidates (`$BASE` is the merge base with v2-dev, as in pre-review). For each one, the reviewer asks whether a legal input can carry that value. If it can, "absent" needs its own state, and a spec drives the largest legal value through the path that tests for the sentinel.

## Partial requires compile alone

**Rule:** a file under `src/amber` that another `src/amber` file or a `spec/fixtures` program requires directly, without `src/amber.cr` (such as `amber/http2`, `amber/exceptions/exceptions`, `amber/tls`), calls only methods and names only types that its requires define, followed transitively. A method added to a stdlib class by `amber/extensions` is reachable only from code that requires it.

**Why:** the spec suite requires all of Amber, so every method is defined there and the per-file specs pass. A program that requires part of Amber (an HTTP/2 client, the TLS fixtures) then fails to compile, and the failure shows only in the CI job that builds that program.

**Seen in:**
- #2033, round 2: `StreamOutput` called `discards_its_body?`, which only `Amber::Extensions::HTTPServerResponse` defines, so the three TLS fixtures that require `amber/http2` alone stopped compiling (CI 1.22.1: 38 errors) ([`src/amber/http2/stream_response.cr:442`](https://github.com/amberframework/amber/blob/ca52cc02899015629e37f585e839d38735a0a981/src/amber/http2/stream_response.cr#L442)). Fixed in 2384a95a by reading HEAD from the output's own stream.
- #1893: `ValidationFailed` named `Amber::Validators::Error`, defined only under `src/amber/validators`, in `src/amber/exceptions/exceptions.cr`, which `src/amber/http2/client.cr:8` requires alone ([`src/amber/exceptions/exceptions.cr:129`](https://github.com/amberframework/amber/blob/49238b023f745df07d70d0665c1eaa19a6b77a20/src/amber/exceptions/exceptions.cr#L129)). Fixed in 298a4663 by moving the record to `src/amber/validators/error.cr` and requiring it.

**How to check:** when a change adds a call or a type name in such a file, the author builds each program that requires it without `src/amber.cr` with `crystal build --no-codegen` (`grep -rlE '^require "(\.\./)+src/amber/' spec/fixtures --exclude-dir=compile | xargs grep -LE '^require "(\.\./)+src/amber"$'` lists them: today the three `spec/fixtures/http2/tls_*.cr` programs and `spec/fixtures/tls/https_app.cr`; the `compile/` fixtures are written not to compile) and names the builds under the pull request's Testing section. The reviewer checks that list against the changed files.
