# 0059. The memory job adapter refuses a new job once 100000 wait, set by its constructor, and caps failed jobs at max_retained_jobs

Date: 2026-12-16. Pull request: #2165. Issue: #2159.

## What was chosen
`Amber::Jobs::MemoryQueueAdapter` holds at most `max_pending_jobs` jobs waiting to run, its queues and its scheduled list counted together. The limit is a constructor argument, `MemoryQueueAdapter.new(max_pending_jobs: n)`, a `UInt32` from 1 to 1000000 (`MAX_PENDING_JOBS_LIMIT`), 100000 by default (`DEFAULT_MAX_PENDING_JOBS`); 0 and 1000001 raise `ArgumentError` "max_pending_jobs must be between 1 and 1000000, got <n>". At the cap, `enqueue`, `schedule` and `retry_failed` raise `Amber::Jobs::PendingJobsLimitError` "The memory job adapter already holds <cap> pending jobs (max_pending_jobs), so it refused <job class> job <id>". The one exception is a job `dequeue` handed out that comes back once (a worker's retry, which arrives through `schedule`): it is let in. The adapter remembers at most `max_pending_jobs` running jobs; past that, `dequeue` forgets the oldest, so a job a worker took and never reported on cannot grow that record without limit. The count therefore passes the cap by at most `max_pending_jobs`, and a retry of a forgotten job is refused like a new one. When that refusal reaches `Amber::Jobs::Worker`'s retry, the worker records the job dead with its own error and the refusal ("<error>; its retry was refused: The memory job adapter already holds <cap> pending jobs ..."), so the job stays in `dead_jobs` and is never lost. The same pending or finished job enqueued again is refused like a new one, and `retry_failed` leaves the job failed when it refuses.

Failed jobs (`mark_failed`) are capped at `max_retained_jobs`, counted apart from completed and dead jobs, the oldest dropped first, as decision 0050 does for completed and dead jobs.

## Why
Without a pending cap a producer that outpaces the workers grows the process until the kernel kills it, and every accepted job is lost with it. A refusal at enqueue time tells the producer at once, while it can still retry or shed load. Counting queued and scheduled jobs together bounds the memory both use.

100000 is far above the backlog of a development app or a test, and holds memory to that many small envelopes (payload size is the application's, so bytes are not measured here: unverified). 1000000 is the ceiling because this adapter is for development, tests and small single-process apps; a deployment that needs a deeper backlog needs a durable adapter. `UInt32` is the smallest unsigned type that holds 1000000.

The retry exemption keeps the worker from losing a job it already accepted: refusing the retry would drop a job the app was told was queued.

Failed jobs reuse `max_retained_jobs` because they are history of the same kind as dead jobs; decision 0050's reason (each kind its own cap, so one kind cannot push out another) applies unchanged.

## Evidence
- `spec/amber/jobs/memory_queue_adapter_spec.cr` "pending-job cap (#2159)": with a cap of 3, three jobs (queued, in a second queue, and scheduled) are accepted; the fourth from `enqueue` or `schedule` raises `PendingJobsLimitError` with the whole message; a worker's retry is accepted at the cap once, and the same pending job enqueued again is refused; a job is accepted again once a worker takes one.
- Same file, "failed-job retention (#2159)": with `max_retained_jobs` 3, three failed jobs are kept and the fourth drops the first from `failed_size` and `all_jobs`.

## Rejected
- A `jobs.max_pending_jobs` YAML setting and `AMBER_JOBS_MAX_PENDING_JOBS`: no app has asked to tune the backlog of the development adapter; the constructor argument covers a test or app that does, and a setting can be added later without changing this cap.
- Reusing `max_retained_jobs` (default 1000) for the pending cap: it counts history, and 1000 is too small for a burst of enqueues.
- Dropping the oldest pending job instead of refusing: it loses work the app was told was accepted, without a word.
- Refusing a worker's retry at the cap: it loses a job already accepted.

## What would change it
A report of an app that needs to tune the backlog through configuration (then add the setting), or measured envelope memory showing 100000 is too large for the apps that use this adapter.
