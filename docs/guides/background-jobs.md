# Background Jobs

Amber::Jobs provides in-process background job processing for tasks that should not block HTTP request handling. Jobs are defined as classes with a `perform` method, serialized to JSON for queue storage, and executed by configurable worker fibers. Use background jobs for sending emails, processing uploads, calling external APIs, or any work that takes more than a few hundred milliseconds.

## Quick Start

The paths below are relative to the application root—the directory containing
`shard.yml`.

**File: `src/jobs/send_welcome_email.cr` — create this file.**

```crystal
# Define a job
class SendWelcomeEmail < Amber::Jobs::Job
  include JSON::Serializable

  property user_id : Int64

  def initialize(@user_id : Int64)
  end

  def perform
    user = User.find(user_id)
    WelcomeMailer.new(user.name, user.email)
      .to(user.email)
      .subject("Welcome!")
      .deliver
  end
end

# Register the job class (required for deserialization)
Amber::Jobs.register(SendWelcomeEmail)
```

**File: `src/my_app.cr` — require all jobs before `config/routes`. Replace
`my_app` with the generated application filename.**

```crystal
require "./jobs/**"
require "../config/routes"
```

**File: `src/controllers/users_controller.cr` — enqueue after the user has
been validated and saved.**

```crystal
# Enqueue a job
SendWelcomeEmail.new(user_id: 42_i64).enqueue
```

## Defining Jobs

Every job must inherit from `Amber::Jobs::Job`, include `JSON::Serializable`, and implement the abstract `perform` method. Any instance variables decorated with `property` will be serialized when the job is enqueued and deserialized when executed.

```crystal
class ProcessUpload < Amber::Jobs::Job
  include JSON::Serializable

  property file_path : String
  property user_id : Int64

  def initialize(@file_path : String, @user_id : Int64)
  end

  def perform
    # Your processing logic here
  end
end
```

### Job Registration

Every job class must be registered with the Amber::Jobs system so the worker can reconstruct the job instance from its serialized JSON payload:

```crystal
Amber::Jobs.register(ProcessUpload)
Amber::Jobs.register(SendWelcomeEmail)
```

Registration is typically done at application startup, before any jobs are enqueued or workers are started.
The `require "./jobs/**"` entry in `src/my_app.cr` is the normal application
placement; the registration line stays beside the job class so it cannot be
loaded without registering its deserializer and retry policy.

A job is registered under its fully qualified class name, the same name
`enqueue` records in the envelope, so registering inside a module works:

```crystal
module Billing
  class ChargeJob < Amber::Jobs::Job
    # ...
  end

  Amber::Jobs.register(ChargeJob) # registered as "Billing::ChargeJob"
end
```

### Customizing Queue and Retry Behavior

Override class methods to customize per-job behavior:

```crystal
class CriticalNotification < Amber::Jobs::Job
  include JSON::Serializable

  property message : String

  def initialize(@message : String)
  end

  def perform
    # Send critical notification
  end

  # Override the default queue name (default: "default")
  def self.queue : String
    "critical"
  end

  # Override the maximum retry attempts (default: 3)
  def self.max_retries : Int32
    5
  end

  # Override the retry backoff strategy (default: exponential 2^attempt
  # seconds, capped at 2^20 seconds, about 12 days, from attempt 20 on)
  def self.retry_backoff(attempt : Int32) : Time::Span
    (attempt * 10).seconds  # Linear backoff: 10s, 20s, 30s, ...
  end
end
```

## Enqueueing Jobs

The `enqueue` method places the job in the queue for background processing. It returns a `JobEnvelope` containing the job's metadata.

```crystal
# Enqueue to the default queue
SendWelcomeEmail.new(user_id: 42_i64).enqueue

# Enqueue with a delay
SendWelcomeEmail.new(user_id: 42_i64).enqueue(delay: 5.minutes)

# Enqueue to a specific queue (overrides the class default)
SendWelcomeEmail.new(user_id: 42_i64).enqueue(queue: "low_priority")

# Capture the envelope for tracking
envelope = SendWelcomeEmail.new(user_id: 42_i64).enqueue
puts envelope.id       # UUID string
puts envelope.status   # JobEnvelope::Status::Pending
```

### JobEnvelope

The `JobEnvelope` struct wraps a job with metadata for queue management:

| Field | Type | Description |
|-------|------|-------------|
| `id` | `String` | Unique UUID for this job instance |
| `job_class` | `String` | Fully qualified Crystal class name |
| `payload` | `String` | JSON-serialized job data |
| `queue` | `String` | Queue name (e.g., "default", "critical") |
| `attempts` | `Int32` | Number of execution attempts so far |
| `max_retries` | `Int32` | Maximum retry attempts before marking dead |
| `scheduled_at` | `Time` | When the job should execute |
| `created_at` | `Time` | When the job was originally enqueued |
| `status` | `Status` | Current lifecycle status (Pending, Running, Completed, Failed, Dead) |
| `last_error` | `String?` | Error message from the most recent failure |

## Configuration

Configuration is set through the `Amber::Jobs` module:

```crystal
Amber::Jobs.configure do |config|
  config.adapter = :memory
  config.queues = ["default", "critical", "low"]
  config.workers = 2
  config.polling_interval = 1.second
  config.scheduler_interval = 5.seconds
  config.work_stealing_enabled = true
  config.is_auto_start_enabled = true
end
```

### Configuration Options

| Option | Default | Description |
|--------|---------|-------------|
| `adapter` | `:memory` | Queue storage backend |
| `list_of_queues` / `queues` | `["default"]` | Queue names in priority order |
| `number_of_workers` / `workers` | `1` | Number of worker fibers |
| `polling_interval` | `1.second` | How often workers check for jobs (above zero, at most one day) |
| `scheduler_interval` | `5.seconds` | How often the scheduler promotes delayed jobs (above zero, at most one day) |
| `is_work_stealing_enabled` / `work_stealing_enabled` | `false` | Enable idle-server job processing |
| `is_auto_start_enabled` | `false` | Auto-start workers when Amber server starts |
| `max_retained_jobs` | `1000` | The most completed jobs, and separately the most dead and the most failed jobs, the memory adapter keeps (1 to 10000; the oldest are forgotten) |

### YAML Configuration

`Amber::Jobs.configuration` starts from the `jobs:` section of your environment
YAML file; changes made in code afterward (`Amber::Jobs.configure` or
`Amber::Server.configure`) take precedence. The two intervals take whole or
decimal seconds. The settings are checked when the
configuration is built: fewer than one worker, a polling or scheduler interval
that is not above 0 and at most 86400 seconds (one day), or an `adapter` other
than `memory` raises `Amber::Exceptions::ConfigurationError`. Setting an
interval of zero or less, or longer than one day, in code raises it too, as
does building an `Amber::Jobs::Worker` or `Amber::Jobs::Scheduler` with one.
`Amber::Jobs.stop` ends a
worker or scheduler waiting between polls at once, however long the interval. A
`max_retained_jobs` below 1 or above 10000 raises it as the YAML loads, and so
does its setter. A custom adapter is set in code with
`Amber::Jobs.adapter = ...`, and `adapter` stays out of the YAML:

```yaml
jobs:
  adapter: "memory"
  workers: 2
  auto_start: true
  polling_interval_seconds: 1.0
  scheduler_interval_seconds: 5.0
  work_stealing: false
  max_retained_jobs: 1000
```

All jobs configuration values can be overridden with environment variables:

```bash
AMBER_JOBS_ADAPTER=memory
AMBER_JOBS_WORKERS=4
AMBER_JOBS_AUTO_START=true
AMBER_JOBS_POLLING_INTERVAL_SECONDS=0.5
AMBER_JOBS_WORK_STEALING=true
AMBER_JOBS_MAX_RETAINED_JOBS=500
```

These variables apply to a settings file as it loads. They do not apply to a
config your code assigns with `settings.app_config = config`: that assignment
copies the config's `jobs` values into `Amber::Jobs.configuration`, replacing
earlier changes made in code. A config with no `jobs:` section, whose `jobs`
values are still the defaults, leaves `Amber::Jobs.configuration` as it is.

## Workers

Workers run in background fibers, polling configured queues for available jobs. They check queues in priority order, processing the first available job found.

```crystal
# Workers are created and started automatically by Amber::Jobs.start
# Manual worker creation (for advanced use):
worker = Amber::Jobs::Worker.new(
  adapter: Amber::Jobs.adapter,
  list_of_queues: ["critical", "default", "low"],
  polling_interval: 1.second
)
worker.start
```

A worker you built can be stopped and started again. `stop` returns at once,
and the worker finishes the job it is running. A `start` during that job
returns at once too, and polling begins again when the job is done, so one
worker never runs two jobs at the same time.

### Work Stealing

When work stealing is enabled, the system spawns additional workers that only process jobs when no HTTP requests are pending. This allows idle web server instances to contribute to job processing without impacting request latency.

```crystal
Amber::Jobs.configure do |config|
  config.work_stealing_enabled = true
end
```

The work-stealing worker monitors `Worker.pending_request_count` behind a mutex
and only dequeues jobs when this count is zero. Ordinary HTTP requests are
counted by Amber's outer request pipeline and decremented in an `ensure` block.
Upgraded WebSocket connections are excluded after the handshake, so persistent
connections do not leave the server permanently non-idle.

This signal means “no request handler is active”; it is not CPU or memory
telemetry. A job that has started is not preempted if a request arrives. Measure
job duration and request tail latency before enabling this on a production web
process.

## Scheduler

The Scheduler runs in a background fiber and, on each tick, calls the adapter's `promote_due_jobs` to move scheduled jobs whose time has come into their queues. `enqueue(delay:)` and worker retries reach the adapter through `schedule`. In the `MemoryQueueAdapter`, scheduled job promotion also happens during dequeue.

```crystal
scheduler = Amber::Jobs::Scheduler.new(
  adapter: Amber::Jobs.adapter,
  interval: 5.seconds
)
scheduler.start
```

The scheduler is started automatically when you call `Amber::Jobs.start`.

## Queue Adapters

### MemoryQueueAdapter (Default)

The built-in `MemoryQueueAdapter` stores jobs in memory using Mutex-protected data structures. It supports scheduled jobs, completion tracking, failure tracking, and dead job management.

Suitable for: development, testing, and single-instance applications.

Limitations: job data is lost when the application restarts.

The memory adapter is process-local. It keeps at most `jobs.max_retained_jobs`
(default 1000, at most 10000) completed jobs and, separately, at most that many
dead jobs and that many failed jobs: when one more of a kind is recorded, the
oldest of that kind is forgotten, so `dead_jobs` and `all_jobs` list the newest.
It holds at most `max_pending_jobs` jobs waiting to run, queued and scheduled
together (default 100000, 1 to 1000000, set with
`Amber::Jobs::MemoryQueueAdapter.new(max_pending_jobs: 20_000_u32)`). Past
that, `enqueue`, `schedule` and `retry_failed` raise
`Amber::Jobs::PendingJobsLimitError` for a job; a worker's retry of a job it took from the adapter is still accepted
once, if that job is among the newest `max_pending_jobs` jobs taken and not yet
reported on. When a retry is refused, the worker records the job dead with its
error and the refusal, so it appears in `dead_jobs`. Amber imposes no cap on payload size. It cannot share work
between application processes. Use it for development, tests, and deliberately
small single-process deployments where lost jobs and application-memory growth
are acceptable. A durable adapter must define its own payload-size, queue-size,
retention, timeout, and retry limits.

### Writing a Custom Adapter

Inherit from `Amber::Jobs::QueueAdapter` and implement all abstract methods.
`enqueue(delay:)` and the worker's retries reach the adapter through
`schedule`, so `promote_due_jobs` must move due scheduled jobs into their
queues; the Scheduler calls it on each tick. An adapter whose `dequeue`
already returns due scheduled jobs implements it as an empty method. When
`schedule` raises for a worker's retry (a lost connection, for example), the
worker records the job dead through `record_dead_job` with the reason
"<job error>; its retry was refused: <adapter error>" (the adapter error's
class name when its message is blank) and goes on to the next job. If
`record_dead_job` raises as well, `process_next_job` raises
`Amber::Jobs::JobLostError` naming the job and both errors; the worker's loop
logs that message as an error and goes on.

A dead job never runs. So `schedule` raises only when nothing was stored,
where the adapter can tell, and `record_dead_job` and `mark_dead` (or
`mark_failed`, when `mark_dead` is inherited) delete any copy of the job still
stored in a queue or the scheduled set, by id, in the same write that records
it dead where the store allows. That covers a retry stored just before a lost
reply. Check an adapter against this rule in its own spec
([decision 0063](../decisions/0063-a-dead-job-leaves-no-stored-copy.md)):

```crystal
require "amber/testing"

it "meets Amber's dead-job rule" do
  Amber::Testing::QueueAdapterContract.check_dead_jobs_never_run { RedisQueueAdapter.new(test_redis) }
end
```

```crystal
# Written for the jgaskins/redis shard (`redis`, 0.16.0). Its `Redis::Client`
# runs each command on a connection from its pool, so a method that reads and
# then writes does both inside `watching(...) do |connection|`, on the one
# connection that holds the WATCH; `watching` sends UNWATCH when the block
# ends, so a block that raises hands no WATCH back to the pool. That shard
# reconnects in place when a command meets `IO::Error`, and a reconnect
# between WATCH and EXEC drops the WATCH without a signal this class could
# read, so such a transaction commits unguarded.
#
# Queue lists and the scheduled sorted set hold job ids only; each job's
# JSON lives in the "jobs" hash under its id, so a dead job's id can be
# removed from every list and the set by value (LREM, ZREM). A job waits
# at most once: storing it again removes its id first, from the queue it
# was stored under (kept in "job_queue:<id>") as well as the one it goes
# to. Each method that reads before it writes WATCHes a key that every
# conflicting write also writes, so a concurrent write aborts the MULTI and
# the method reads again, in at most MAX_TRANSACTION_ATTEMPTS attempts.
# Nothing here deletes a job's record ("jobs") or its "job_queue:<id>" key;
# an app that keeps Redis small adds its own retention for both.
class RedisQueueAdapter < Amber::Jobs::QueueAdapter
  # How many attempts (the first one included) a method makes at its MULTI
  # while a watched key keeps changing before EXEC, before it raises
  # `TransactionConflictError`.
  MAX_TRANSACTION_ATTEMPTS = 5_u8

  # Raised when other clients kept changing a watched key on every attempt.
  class TransactionConflictError < Exception
  end

  def initialize(@redis : Redis::Client)
  end

  def enqueue(envelope : Amber::Jobs::JobEnvelope) : Nil
    commit_watched("enqueue of job #{envelope.id}") do
      watching("job_queue:#{envelope.id}") do |connection|
        earlier_queue = stored_queue(connection, envelope.id)
        connection.multi do |transaction|
          transaction.hset("jobs", envelope.id, envelope.to_json)
          transaction.set("job_queue:#{envelope.id}", envelope.queue)
          transaction.hdel("dead", envelope.id)
          transaction.zrem("scheduled", envelope.id)
          transaction.lrem("queue:#{earlier_queue}", 0, envelope.id) if earlier_queue && earlier_queue != envelope.queue
          transaction.lrem("queue:#{envelope.queue}", 0, envelope.id)
          transaction.lpush("queue:#{envelope.queue}", envelope.id)
        end
      end
    end
  end

  # Skips an id recorded dead, so a dead job never runs even if its id
  # reaches a queue by some path this example does not foresee.
  def dequeue(queue : String) : Amber::Jobs::JobEnvelope?
    while id = @redis.rpop("queue:#{queue}")
      next if @redis.hget("dead", id)
      if data = @redis.hget("jobs", id)
        return Amber::Jobs::JobEnvelope.from_json(data)
      end
    end
    nil
  end

  def schedule(envelope : Amber::Jobs::JobEnvelope, at : Time) : Nil
    envelope.scheduled_at = at
    commit_watched("schedule of job #{envelope.id}") do
      watching("job_queue:#{envelope.id}") do |connection|
        earlier_queue = stored_queue(connection, envelope.id)
        connection.multi do |transaction|
          transaction.hset("jobs", envelope.id, envelope.to_json)
          transaction.set("job_queue:#{envelope.id}", envelope.queue)
          transaction.hdel("dead", envelope.id)
          transaction.lrem("queue:#{earlier_queue}", 0, envelope.id) if earlier_queue && earlier_queue != envelope.queue
          transaction.lrem("queue:#{envelope.queue}", 0, envelope.id)
          transaction.zadd("scheduled", at.to_unix_f, envelope.id)
        end
      end
    end
  end

  # Moves the due ids in one transaction: ZREM and LPUSH run together or
  # not at all. It watches the scheduled set and each due job's
  # "job_queue:<id>", so a dead record, a requeue (even one that keeps the
  # score) or another instance promoting between the reads and EXEC aborts
  # the transaction, and the set is read again.
  def promote_due_jobs : Nil
    commit_watched("promote_due_jobs") do
      watching("scheduled") do |connection|
        list_of_due_ids = connection.zrange("scheduled", "-inf", Time.utc.to_unix_f.to_s, by: :score).map(&.as(String))
        next [] of Redis::Value if list_of_due_ids.empty?
        list_of_due_ids.each { |id| connection.watch("job_queue:#{id}") }
        list_of_moves = list_of_due_ids.compact_map { |id| stored_queue(connection, id).try { |queue| {id, queue} } }
        connection.multi do |transaction|
          list_of_due_ids.each { |id| transaction.zrem("scheduled", id) }
          list_of_moves.each { |id, queue| transaction.lpush("queue:#{queue}", id) }
        end
      end
    end
  end

  # A dead job never runs: its id leaves its queue and the scheduled set in
  # the same transaction that records it dead.
  def record_dead_job(envelope : Amber::Jobs::JobEnvelope, error : String) : Nil
    envelope.mark_as_dead(error)
    commit_watched("dead record of job #{envelope.id}") do
      watching("job_queue:#{envelope.id}") do |connection|
        earlier_queue = stored_queue(connection, envelope.id)
        connection.multi do |transaction|
          transaction.lrem("queue:#{earlier_queue}", 0, envelope.id) if earlier_queue && earlier_queue != envelope.queue
          transaction.lrem("queue:#{envelope.queue}", 0, envelope.id)
          transaction.zrem("scheduled", envelope.id)
          transaction.hset("jobs", envelope.id, envelope.to_json)
          transaction.hset("dead", envelope.id, error)
        end
      end
    end
  end

  def mark_dead(id : String, error : String) : Nil
    commit_watched("dead mark of job #{id}") do
      watching("job_queue:#{id}") do |connection|
        earlier_queue = stored_queue(connection, id)
        connection.multi do |transaction|
          transaction.lrem("queue:#{earlier_queue}", 0, id) if earlier_queue
          transaction.zrem("scheduled", id)
          transaction.hset("dead", id, error)
        end
      end
    end
  end

  def size(queue : String) : Int32
    @redis.llen("queue:#{queue}").to_i32
  end

  def clear(queue : String) : Nil
    @redis.del("queue:#{queue}")
  end

  def mark_completed(id : String) : Nil
    @redis.hset("completed", id, Time.utc.to_rfc3339)
  end

  def mark_failed(id : String, error : String) : Nil
    @redis.hset("failed", id, error)
  end

  def retry_failed(id : String) : Nil
    if @redis.hdel("failed", id) == 1
      if data = @redis.hget("jobs", id)
        enqueue(Amber::Jobs::JobEnvelope.from_json(data))
      end
    end
  end

  # HGETALL answers field, value, field, value.
  def dead_jobs : Array(Amber::Jobs::JobEnvelope)
    @redis.hgetall("dead").each_slice(2).compact_map do |(id, _error)|
      @redis.hget("jobs", id.as(String)).try { |data| Amber::Jobs::JobEnvelope.from_json(data) }
    end.to_a
  end

  def all_jobs : Array(Amber::Jobs::JobEnvelope)
    @redis.hgetall("jobs").each_slice(2).map { |(_id, data)| Amber::Jobs::JobEnvelope.from_json(data.as(String)) }.to_a
  end

  # The queue job *id* was last stored under: its "job_queue:<id>" key, or,
  # for a job stored before that key existed, the queue in its JSON. Read on
  # the watching connection.
  private def stored_queue(connection : Redis::Connection, id : String) : String?
    connection.get("job_queue:#{id}") || connection.hget("jobs", id).try { |data| Amber::Jobs::JobEnvelope.from_json(data).queue }
  end

  # Yields a pooled connection that WATCHes *keys*, and sends UNWATCH on
  # it however the block ends; after EXEC or DISCARD that UNWATCH finds
  # nothing left to clear. The client's pool runs this whole block again,
  # on a new connection, when it loses one (`DB::PoolResourceLost`, for
  # example from that UNWATCH on a dead socket). Once the block has
  # returned, a rerun only sends UNWATCH and returns the first result, so
  # a transaction that committed is not run a second time. A block that
  # raised before it returned runs again in full and reads its keys again.
  # That includes a block whose EXEC reply was lost after the server
  # committed, which no client can tell from an EXEC that never ran. Each
  # block here computes its writes from what it reads, so that rerun leaves
  # the same state only when no other client changed those keys in between:
  # if a worker dequeued the job in that window, the rerun of `enqueue`
  # queues it again and the job runs a second time.
  private def watching(*keys : String, & : Redis::Connection -> Array(Redis::Value)?) : Array(Redis::Value)?
    has_returned = false
    result = nil
    @redis.watch(*keys) do |connection|
      begin
        unless has_returned
          result = yield connection
          has_returned = true
        end
        result
      ensure
        connection.unwatch
      end
    end
  end

  # Runs the block (a WATCH block whose last expression is its MULTI) until
  # it returns a list rather than nil: EXEC's replies, or an empty list when
  # there was nothing to write. At most MAX_TRANSACTION_ATTEMPTS attempts.
  private def commit_watched(operation : String, & : -> Array(Redis::Value)?) : Nil
    MAX_TRANSACTION_ATTEMPTS.times do
      return if yield
    end
    raise TransactionConflictError.new(
      "#{operation} gave up after #{MAX_TRANSACTION_ATTEMPTS} attempts: a watched key changed before EXEC each time"
    )
  end
end

# Set the custom adapter
Amber::Jobs.adapter = RedisQueueAdapter.new(Redis::Client.new)
```

### QueueAdapter Abstract Methods

| Method | Description |
|--------|-------------|
| `enqueue(envelope)` | Add a job to the queue |
| `dequeue(queue)` | Remove and return the next ready job, or nil |
| `schedule(envelope, at)` | Schedule a job for future execution; delayed jobs and retries arrive here |
| `promote_due_jobs` | Move due scheduled jobs into their queues; the Scheduler calls it each tick (an empty method when `dequeue` already returns due scheduled jobs) |
| `size(queue)` | Count of pending jobs in a queue |
| `clear(queue)` | Remove all jobs from a queue |
| `mark_completed(id)` | Mark a job as completed |
| `mark_failed(id, error)` | Mark a job as failed |
| `retry_failed(id)` | Re-enqueue a failed job |
| `dead_jobs` | Return all dead jobs |
| `all_jobs` | Return all tracked jobs |
| `mark_dead(id, error)` | Optional: mark a job dead (default: `mark_failed(id, error)`) |
| `record_completed_job(envelope)`, `record_dead_job(envelope, error)` | Optional: the worker calls these with the envelope it ran, which carries its attempts and error (default: forward to `mark_completed(id)` and `mark_dead(id, error)`) |
| `close` | Optional cleanup on shutdown |
| `healthy?` | Optional health check (default: true) |

An override of `mark_completed` or `mark_dead` keeps the `id : String`
restriction shown in the table.

Upgrading an adapter written for an earlier V2 beta: add `promote_due_jobs`.
Delayed jobs and retries used to arrive through `enqueue`; they now arrive
through `schedule`, and the compiler reports the missing method.

## Starting and Stopping

```crystal
# Start the jobs system (workers + scheduler)
Amber::Jobs.start

# Stop all workers and the scheduler
Amber::Jobs.stop

# Reset state (useful in tests)
Amber::Jobs.reset
```

When `is_auto_start_enabled` is true in configuration (`jobs.auto_start: true` in YAML), `Amber::Server#start` calls `Amber::Jobs.auto_start`, which starts the jobs system before the server takes requests. Calling `Amber::Jobs.start` while the system is running does nothing.

## Testing Jobs

Test jobs by calling `perform` directly or by using the `MemoryQueueAdapter` to verify enqueueing behavior:

```crystal
describe SendWelcomeEmail do
  before_each do
    Amber::Jobs.reset
    Amber::Jobs.register(SendWelcomeEmail)
  end

  it "performs the job" do
    job = SendWelcomeEmail.new(user_id: 1_i64)
    # Call perform directly to test the job logic
    job.perform
  end

  it "enqueues to the correct queue" do
    envelope = SendWelcomeEmail.new(user_id: 1_i64).enqueue
    envelope.queue.should eq("default")
  end

  it "enqueues with delay" do
    envelope = SendWelcomeEmail.new(user_id: 1_i64).enqueue(delay: 5.minutes)
    envelope.scheduled_at.should be > Time.utc
  end

  it "processes through the worker" do
    SendWelcomeEmail.new(user_id: 1_i64).enqueue

    worker = Amber::Jobs::Worker.new(
      adapter: Amber::Jobs.adapter,
      list_of_queues: ["default"]
    )
    worker.process_next_job.should be_true
    worker.jobs_processed.should eq(1)
  end
end
```

## Source Files

- `src/amber/jobs.cr` -- Module entry point, registry, start/stop
- `src/amber/jobs/job.cr` -- Abstract Job base class
- `src/amber/jobs/job_envelope.cr` -- JobEnvelope struct with lifecycle management
- `src/amber/jobs/worker.cr` -- Worker fiber with polling and retry logic
- `src/amber/jobs/scheduler.cr` -- Scheduler fiber for delayed job promotion
- `src/amber/jobs/configuration.cr` -- Configuration class
- `src/amber/jobs/queue_adapter.cr` -- Abstract QueueAdapter base class
- `src/amber/jobs/memory_queue_adapter.cr` -- In-memory adapter implementation
