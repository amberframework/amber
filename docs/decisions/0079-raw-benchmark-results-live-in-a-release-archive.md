# 0079. Raw benchmark results live in a release archive, and a checkout stays under 5,000 files

Date: 2026-12-23. Pull request: #2390. Issue: #2329.

## What was chosen

- Round 28's raw results are one archive on the GitHub release `v2.0.0-beta.24`. Git keeps the archive's
  SHA-256 (`raw_results.lock.json`) and the SHA-256 of every file in it (`raw_results.sha256.gz`), beside the
  harness. `fetch_raw_results.rb` checks both before it writes a file.
- The split follows one rule. In a card folder (`AC<n>/`) and in `attempts/`, files ending in `.md`, `.rb`, `.sh`
  and `.cr` stay in Git, and every other file is raw. `harness/` and `frameworks/` stay whole.
- CI fails when Git tracks 5,000 files or more, and when the files a pull request adds total 20,000,000 bytes or
  more (`scripts/check_checkout_size.rb`).

## Why

Minecart installs a shard with `git checkout`, so every app that uses Amber received the benchmark output of
Round 28. Those files were 98% of the checkout and no app reads them. A reader still needs them to trace a
published number, so they need a permanent address and a hash that this repository vouches for.

## Evidence

Measured on 2026-12-23 at commit d9b10b76 and on this change:

- Tracked files: 85,283 before, 1,827 after. Bytes in them: 609.7 MB before, 19.3 MB after.
- The archive: 83,467 files, 593,931,537 bytes, 142,449,094 bytes compressed.
- `raw_results.sha256.gz` is 3,539,515 bytes, because a hash does not compress. It is the largest file left.

## Rejected

- A release of its own for the data: the project's release list names versions, and the website and other readers take
  every entry for one. The last version whose checkout holds the same results carries the archive instead.
- Git LFS: a checkout without LFS gets pointer files, one for each result, so the file count stays.
- A second repository: one more place to maintain, and its history would hold the same objects.
- A split by folder ("every session folder is raw"): it would move the per-session tables that people read, and
  leave raw browser and compiler runs, which sit outside session folders, in Git.
- Rewriting Git history: every published commit and tag would change. An old commit still downloads the old files.

## What would change it

- The tracked files come near 5,000 through source, specs and documents alone.
- GitHub releases stop being a place where the archive can be downloaded without an account.
