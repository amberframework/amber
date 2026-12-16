# 0063. A job recorded dead leaves no stored copy behind, so it never runs

Date: 2026-12-16. Pull request: #2210. Issue: #2196. Amended by pull request #2227 (issue #2216): one waiting copy per job, a check for a retry due later and for `mark_dead` on a scheduled retry, and the guide's Redis adapter skips dead ids at `dequeue`. Amended by pull request #2262 (issue #2257): the guide promotes in one transaction and drops a requeued id from its earlier queue.

## What was chosen
When `Amber::Jobs::Worker` retries a failed job and the adapter's `schedule` raises, the worker records the job dead (#2195). Dead is the job's single end state, even when `schedule` stored the retry before it raised (a write that succeeded and a reply that was lost). The adapter contract in `Amber::Jobs::QueueAdapter` now says:

- `schedule` raises only when nothing was stored, where the adapter can tell.
- `record_dead_job` and `mark_dead` take any copy of the job still stored in a queue or the scheduled set out of it, so a dead job never runs. An adapter that inherits the default `mark_dead` (which records the job failed) does this in `mark_failed`.

What a third-party adapter does to meet it:

1. In `schedule`, check everything that can refuse (capacity, validation) before writing, and raise only before the write, where it can.
2. In `record_dead_job` and `mark_dead` (or `mark_failed`, when `mark_dead` is inherited), delete the job by id from its queue and from the scheduled set, in the same write that records it dead where the store allows. A SQL adapter deletes the job's pending rows by id; a Redis adapter removes the id from the job's queue list and its scheduled sorted set. Moving a due retry into its queue is one transaction: the guide's Redis example watches the scheduled set and runs ZREM and LPUSH in one MULTI, so a dead record or a requeue between its read and EXEC aborts the move and it reads again (#2257). Its `dequeue` also skips an id recorded dead. Storing the job again clears its dead mark, so the same store removes its id from the scheduled set, its queue list and the queue it was stored under before: the guide keeps one waiting copy per id, across queues.
3. Run `Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { MyAdapter.new(...) }` (from `require "amber/testing"`) in its own spec, against a fresh, empty store for each check. It covers a due retry still scheduled, a retry already moved into its queue, a queued job marked dead by id, a due retry marked dead by id, and a retry scheduled `LATER_RETRY_DELAY` (200 ms) ahead, and raises `Spec::AssertionFailed` naming the case the adapter fails. Most cases schedule their retries one second in the past and read them back with `promote_due_jobs` and `dequeue` at once, so the adapter must accept a past time (a retry with no backoff is one) and read its own writes. The later retry is waited for, so the check takes about 200 ms.

`Amber::Jobs::MemoryQueueAdapter` meets both rules: its `schedule` checks the pending cap before it stores anything, and its dead record takes a stored copy out. A job waits at most once: `enqueue`, `schedule` and `retry_failed` take out a copy already waiting under the same id, after the pending cap let the job in, and the adapter keeps the waiting copy of each id. The dead record takes that copy out. It finds the copy in its scheduled list, sorted by `scheduled_at`, by binary search on the stored copy's time and a walk over the jobs that share that time, comparing ids. When the copy is not in the scheduled list it scans the job's own queue, whatever the wall clock says, so a copy promoted before the clock stepped back is found too. A job the worker took and never stored again has no waiting copy, and skips both.

## Why
The worker cannot tell whether a raising `schedule` stored anything, so it has to pick one state for the job. Dead is safe either way. If nothing was stored, the job is dead and listed. If the retry was stored, the dead record takes it out, so the job does not run again after it was reported dead. Jobs are not required to be idempotent, so a job that runs a second time after being reported dead can repeat its side effects (a second charge, a second email). A job left dead can be looked at and requeued on purpose.

Taking the copy out in the dead record, rather than asking the adapter whether it stored the retry, adds no method to `QueueAdapter`. The check works even for a store that cannot answer "was it written" after a lost reply. The rule for `schedule` alone was not enough: an adapter cannot always know.

The binary search keeps the ordinary dead path cheap in the memory adapter: up to 1000000 jobs can wait (decision 0059), and a dead record that scanned them all would stall every enqueue behind the mutex. The one linear scan left is over the dead job's own queue, and only when its stored copy is not in the scheduled list: a scheduler tick between a raising `schedule` and the dead record, or `mark_dead` on a job still waiting. The scan does not ask the clock whether the copy is due, because a wall clock that steps back after promotion would leave a promoted copy in its queue. A job a worker took and recorded dead in the ordinary way skips both searches, because `dequeue` dropped its waiting copy. Keeping one waiting copy per id is what makes one search enough: with two copies of one id at different times, a search on one time would leave the other. The same search, queue scan included, runs when a job whose id already waits is stored again (`enqueue`, `schedule` or `retry_failed` on a waiting job). Ordinary use does not do that: a worker's retry comes from `dequeue`, which dropped the waiting copy.

## Evidence
- `spec/amber/jobs/worker_spec.cr` "retry stored before the adapter raises (#2196)": an adapter that stores the retry and then raises `IO::Error` leaves the job in `dead_jobs` only, whether the retry was still scheduled or already promoted into its queue.
- `spec/amber/jobs/memory_queue_adapter_spec.cr` "a dead job leaves no stored copy (#2196)": of three copies stored at the same `scheduled_at`, the dead one is taken out wherever it sits among them; neighbors one nanosecond earlier and later stay; a due copy leaves its queue and its place counts free; a copy promoted before the clock stepped back leaves its queue; `mark_dead` takes a queued job out.
- `spec/amber/jobs/memory_queue_adapter_spec.cr` "a job waits at most once (#2216)": a job enqueued and then scheduled, or scheduled twice, waits once; recorded dead or marked dead, it leaves nothing to dequeue; storing it again past the pending cap is refused and leaves its copy.
- `spec/amber/testing/queue_adapter_contract_spec.cr`: the check passes for the memory adapter and names the broken case for an adapter that keeps a stored retry, a queued job, a scheduled retry marked dead, or a retry scheduled for later.
- `spec/amber/docs/guide_redis_queue_adapter_spec.cr`: the guide's `RedisQueueAdapter`, compiled from the guide with its own `class` line, passes the check, and its `dequeue` skips an id pushed after the dead record.

## Rejected
- The worker asks the adapter whether the retry was stored before it records the job dead: this needs a new adapter method, and an adapter that lost the reply cannot answer it reliably.
- Keeping the job scheduled and not recording it dead: when nothing was stored the job is lost, which #2194 fixed.
- Requiring only that `schedule` raise before storing: it cannot be met after a lost reply, and the job would end in both states.

## What would change it
An adapter whose store cannot delete a job by id. That adapter would need a different end state, such as a tombstone checked at `dequeue`, recorded in a new decision.
