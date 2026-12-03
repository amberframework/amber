# AC0 diagnostics on m4-mini-02 (2026-12-03)

These runs explain why the first cloud session fell short of Round 27. Each one builds Round 27's workload server (`benchmarks/schema_contract_http_server.cr`) at a commit, runs it on m4-mini-02, and drives it with oha 1.14.0 (`oha.sha256`) at 16 connections over loopback. Every cell is a 3-second warmup and then three 10-second runs. Server CPU per request is the `ps` CPU-time delta divided by completed requests. The mini is a different machine from the droplet, so compare the ratios, not the absolute numbers.

| What | P1 JSON µs/request | P2 CBOR µs/request |
|---|---|---|
| 36bbceac (Round 27), stock 1.22.3 | 15.1, 14.2, 15.0 | 14.0, 14.7, 13.3 |
| ddb5febe (today's v2-dev), stock 1.22.3 | 29.3, 51.7, 53.4 | 17.2, 17.1, 17.1 |
| 36bbceac, Crystal 1.21.0 / 1.22.3 / 1.21.0 (`compiler-ab-1.21.0-vs-1.22.3.txt`) | 13.6 14.8 12.6 / 14.4 15.1 13.3 / 15.5 14.1 15.6 | 13.3 13.4 13.3 / 12.7 12.8 12.6 / 15.4 15.4 15.4 |
| ddb5febe head again, mini busier | 57.1, 33.0, 57.2 | 23.2, 22.3, 20.3 |
| head plus the fix in amberframework/amber#1494 | 21.2, 17.8, 19.5 | 18.0, 19.9, 18.1 |

- **Bisect** (`step.sh`, `one.rb`; first-parent `36bbceac..ddb5febe`; bad means a worst JSON run above 22 µs; see `bisect.log`, `run.log`): 5944805a is good at 13.8 µs, and 08770de5 (merge of #1419, parameter limits) is bad at 55.1 µs. Probes with an empty line are ones the pool refused because the mini was full; the bisect skipped them.
- **Cause:** since #1419, `ParamBudget#read_bounded` and `#skip_bounded` allocate a 64 KiB heap buffer for every body they read, and every JSON body is read through `read_bounded`. The cloud session's 82 KB allocated per JSON request against 15 KB for CBOR matches this.
- **Compiler:** changing from Crystal 1.21.0 (Round 27) to 1.22.3 makes no measurable difference.
