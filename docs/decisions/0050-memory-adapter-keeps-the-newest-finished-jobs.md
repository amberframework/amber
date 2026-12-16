# 0050. The memory job adapter keeps the newest 1000 completed and 1000 dead jobs, set by jobs.max_retained_jobs

Date: 2026-12-16. Pull request: #2122. Issue: #2016.

## What was chosen
`Amber::Jobs::MemoryQueueAdapter` keeps at most `max_retained_jobs` completed jobs and, counted separately, at most `max_retained_jobs` dead jobs. When one more finishes, the oldest of that kind is dropped from its collection and from the list of every tracked job. The limit is the setting `jobs.max_retained_jobs` (`AMBER_JOBS_MAX_RETAINED_JOBS`), a `UInt16` from 1 to 10000 (`MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT`), 1000 by default (`MemoryQueueAdapter::DEFAULT_MAX_RETAINED_JOBS`). The YAML loader, the environment override and both setters (`JobsConfig#max_retained_jobs=`, `Amber::Jobs::Configuration#max_retained_jobs=`) refuse 0 and 10001 with `ConfigurationError` "jobs.max_retained_jobs must be between 1 and 10000, got <n>".

## Why
Before, every completed and dead job stayed in memory until `close`, so an app with a recurring job grew without bound (#2016). A count cap keeps memory flat and needs no clock or sweeper fiber. Keeping the newest is what the admin listing and specs want: the recent history is the useful part. Completed and dead jobs are capped separately so a burst of successes cannot push out the dead jobs someone needs to inspect.

1000 keeps the recent history of a busy development or single-process app while holding memory to roughly that many small envelopes per kind. 10000 is the ceiling because this adapter is meant for development, tests and small single-process apps. An app that needs a longer history needs a durable adapter, which sets its own retention. `UInt16` is the smallest unsigned type that holds 10000.

## Evidence
- `spec/amber/jobs/memory_queue_adapter_default_retention_spec.cr`: with the default adapter, the 1001st completed (or dead) job drops the first; it fails on the parent commit, which kept all 1001.
- `spec/amber/jobs/memory_queue_adapter_spec.cr` "retention": with a cap of 3, the 4th completed (or dead) job drops the 1st from the collection and from `all_jobs`; pending and dead jobs are untouched by completed ones.
- Memory per envelope is not measured here (unverified); the cap bounds the count, not the bytes, since payload size is the application's.

## Rejected
- A retention period (drop jobs older than a time): it needs a clock check or a sweeper fiber, and memory still grows with the job rate.
- One shared cap for completed and dead jobs: frequent successes would push out the dead jobs.
- No upper limit on the setting: an in-memory adapter asked to keep millions of jobs reintroduces the unbounded growth the issue reports.
- `UInt32` or `Int32`: wider than any accepted value; `UInt16` holds 10000.

## What would change it
Measured envelope memory showing 1000 per kind is too large (or too small) for the apps that use the memory adapter, or a report of a deployment that needs more than 10000 finished jobs in memory without a durable adapter.
