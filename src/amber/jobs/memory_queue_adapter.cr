require "./queue_adapter"

module Amber::Jobs
  # Raised by `MemoryQueueAdapter#enqueue`, `#schedule` and `#retry_failed`
  # when the adapter already holds `max_pending_jobs` jobs waiting to run.
  class PendingJobsLimitError < Exception
  end

  # In-memory implementation of QueueAdapter.
  #
  # This adapter stores jobs in memory using Mutex-protected data structures and
  # provides scheduled job support via a sorted collection checked during dequeue.
  # This is the default queue adapter and is suitable for development, testing,
  # and single-instance applications.
  #
  # **Note**: Job data will be lost when the application restarts since everything
  # is stored in memory. For production applications that require persistence or
  # multi-instance deployments, consider using a Redis-based or database adapter.
  #
  # ## Retention
  #
  # It keeps at most `max_retained_jobs` completed jobs and, separately, at most
  # `max_retained_jobs` dead jobs and at most `max_retained_jobs` failed jobs
  # (`jobs.max_retained_jobs`, default `DEFAULT_MAX_RETAINED_JOBS`). When one
  # more of a kind is recorded, the oldest of that kind is forgotten, so a
  # long-running app with recurring jobs keeps a fixed amount of history
  # (docs/decisions/0050-memory-adapter-keeps-the-newest-finished-jobs.md).
  #
  # It holds at most `max_pending_jobs` jobs waiting to run, queued and
  # scheduled together (default `DEFAULT_MAX_PENDING_JOBS`). `enqueue`,
  # `schedule` and `retry_failed` raise `PendingJobsLimitError` for a job once
  # that many wait. `enqueue` and `schedule` let one kind of job back in past
  # the cap: a job `dequeue` handed out that comes back once, as a worker's
  # retry does through `schedule`. Each running job can do so once, and the
  # adapter remembers at most `max_pending_jobs` running jobs (a job a worker
  # took and never reported on is forgotten first, oldest first), so the
  # count passes the cap by at most `max_pending_jobs`
  # (docs/decisions/0059-memory-adapter-refuses-new-jobs-past-a-pending-cap.md).
  #
  # ## Thread Safety
  #
  # All operations are protected by a Mutex to ensure safe concurrent access
  # from multiple fibers.
  #
  # ## Usage
  #
  # ```
  # adapter = Amber::Jobs::MemoryQueueAdapter.new
  # adapter.enqueue(envelope)
  # job = adapter.dequeue("default")
  # ```
  class MemoryQueueAdapter < QueueAdapter
    # How many completed jobs, how many dead jobs and how many failed jobs the
    # adapter keeps by default.
    DEFAULT_MAX_RETAINED_JOBS = 1_000_u16

    # The largest `max_retained_jobs` a setting may ask for.
    MAX_RETAINED_JOBS_LIMIT = 10_000_u16

    # How many jobs may wait to run, queued and scheduled together, by
    # default.
    DEFAULT_MAX_PENDING_JOBS = 100_000_u32

    # The largest `max_pending_jobs` the adapter accepts.
    MAX_PENDING_JOBS_LIMIT = 1_000_000_u32

    # The most completed jobs, and separately the most dead and the most
    # failed jobs, kept.
    getter max_retained_jobs : UInt16

    # The most jobs that may wait to run, queued and scheduled together.
    getter max_pending_jobs : UInt32

    @queues : Hash(String, Deque(JobEnvelope))
    @scheduled : Array(JobEnvelope)
    @completed : Hash(String, JobEnvelope)
    @failed : Hash(String, JobEnvelope)
    @dead : Hash(String, JobEnvelope)
    @all_envelopes : Hash(String, JobEnvelope)
    # Ids of jobs `dequeue` handed out that have not come back, completed,
    # died or been marked failed, oldest first, at most `max_pending_jobs` of
    # them: `dequeue` forgets the oldest when one more would pass that, so a
    # job a worker takes and never reports on cannot grow it without limit.
    @list_of_running_ids : Set(String)
    # The one copy of each job waiting to run, queued or scheduled, by id.
    # Storing a job whose id already waits takes the earlier copy out first,
    # so a job waits at most once, and a dead record finds the copy it must
    # take out here (docs/decisions/0063-a-dead-job-leaves-no-stored-copy.md).
    @waiting_copy_by_id : Hash(String, JobEnvelope)
    @mutex : Mutex

    # Raises `ArgumentError` when *max_retained_jobs* is 0 or above
    # `MAX_RETAINED_JOBS_LIMIT`, or when *max_pending_jobs* is 0 or above
    # `MAX_PENDING_JOBS_LIMIT`.
    def initialize(@max_retained_jobs : UInt16 = DEFAULT_MAX_RETAINED_JOBS, @max_pending_jobs : UInt32 = DEFAULT_MAX_PENDING_JOBS)
      unless 1_u16 <= @max_retained_jobs <= MAX_RETAINED_JOBS_LIMIT
        raise ArgumentError.new("max_retained_jobs must be between 1 and #{MAX_RETAINED_JOBS_LIMIT}, got #{@max_retained_jobs}")
      end
      unless 1_u32 <= @max_pending_jobs <= MAX_PENDING_JOBS_LIMIT
        raise ArgumentError.new("max_pending_jobs must be between 1 and #{MAX_PENDING_JOBS_LIMIT}, got #{@max_pending_jobs}")
      end
      @queues = Hash(String, Deque(JobEnvelope)).new
      @scheduled = Array(JobEnvelope).new
      @completed = Hash(String, JobEnvelope).new
      @failed = Hash(String, JobEnvelope).new
      @dead = Hash(String, JobEnvelope).new
      @all_envelopes = Hash(String, JobEnvelope).new
      @list_of_running_ids = Set(String).new
      @waiting_copy_by_id = Hash(String, JobEnvelope).new
      @mutex = Mutex.new
    end

    # Adds a job envelope to the appropriate queue.
    #
    # If the envelope's `scheduled_at` is in the future, it is placed in the
    # scheduled set instead of the immediate queue. Otherwise, it is appended
    # to the back of the named queue.
    #
    # A copy of the same job (same id) already waiting, queued or scheduled,
    # is taken out first, so a job waits at most once.
    #
    # Raises `PendingJobsLimitError` when `max_pending_jobs` jobs already wait,
    # unless this job is one `dequeue` handed out, coming back once. The
    # waiting copy counts, so storing it again at the cap is refused and the
    # copy stays.
    def enqueue(envelope : JobEnvelope) : Nil
      @mutex.synchronize do
        check_room_for_new_job(envelope)
        forget_waiting_copy(envelope.id)
        @all_envelopes[envelope.id] = envelope
        @waiting_copy_by_id[envelope.id] = envelope

        if envelope.scheduled_at > Time.utc
          @scheduled << envelope
          @scheduled.sort_by!(&.scheduled_at)
        else
          queue = ensure_queue(envelope.queue)
          queue.push(envelope)
        end
      end
    end

    # Removes and returns the next ready job from the specified queue.
    #
    # Before checking the immediate queue, this method promotes any scheduled
    # jobs whose `scheduled_at` time has passed into their respective queues.
    # Returns nil if no jobs are ready. The job it returns is recorded as
    # running, so `enqueue` or `schedule` lets it back in once past
    # `max_pending_jobs` (a worker's retry). With `max_pending_jobs` jobs
    # already recorded as running, the oldest of them is forgotten and a
    # retry of it is then refused like a new job.
    def dequeue(queue : String) : JobEnvelope?
      @mutex.synchronize do
        promote_scheduled_jobs
        q = @queues[queue]?
        return nil unless q

        envelope = q.shift?
        return nil unless envelope
        @waiting_copy_by_id.delete(envelope.id)
        @list_of_running_ids << envelope.id
        if @list_of_running_ids.size > @max_pending_jobs
          @list_of_running_ids.delete(@list_of_running_ids.first)
        end
        envelope
      end
    end

    # Schedules a job envelope for execution at a specific time.
    #
    # Updates the envelope's `scheduled_at` and places it in the scheduled set.
    # A copy of the same job already waiting, queued or scheduled, is taken
    # out first, so a job waits at most once.
    # Raises `PendingJobsLimitError` when `max_pending_jobs` jobs already wait,
    # unless this job is one `dequeue` handed out, coming back once (a
    # worker's retry).
    def schedule(envelope : JobEnvelope, at : Time) : Nil
      @mutex.synchronize do
        check_room_for_new_job(envelope)
        envelope.scheduled_at = at
        forget_waiting_copy(envelope.id)
        @all_envelopes[envelope.id] = envelope
        @waiting_copy_by_id[envelope.id] = envelope
        @scheduled << envelope
        @scheduled.sort_by!(&.scheduled_at)
      end
    end

    # Returns the number of pending jobs in the specified queue.
    #
    # This counts only jobs in the immediate queue, not scheduled jobs.
    def size(queue : String) : Int32
      @mutex.synchronize do
        q = @queues[queue]?
        return 0 unless q
        q.size.to_i32
      end
    end

    # Removes all jobs from the specified queue.
    def clear(queue : String) : Nil
      @mutex.synchronize do
        if q = @queues[queue]?
          q.each do |env|
            @all_envelopes.delete(env.id)
            @waiting_copy_by_id.delete(env.id)
          end
          q.clear
        end

        # Also remove scheduled jobs for this queue
        removed_ids = [] of String
        @scheduled.reject! do |env|
          if env.queue == queue
            removed_ids << env.id
            true
          else
            false
          end
        end
        removed_ids.each do |id|
          @all_envelopes.delete(id)
          @waiting_copy_by_id.delete(id)
        end
      end
    end

    # Marks a job as completed by its ID.
    def mark_completed(id : String) : Nil
      @mutex.synchronize do
        if envelope = @all_envelopes[id]?
          envelope.mark_as_completed
          store_completed(envelope)
        end
      end
    end

    # Records a completed job from the envelope the worker ran, keeping its
    # attempt count. A job that `close` removed while it ran stays removed.
    def record_completed_job(envelope : JobEnvelope) : Nil
      @mutex.synchronize do
        envelope.mark_as_completed
        store_completed(envelope)
      end
    end

    # Marks a job as failed by its ID, recording the error message. Past
    # `max_retained_jobs` failed jobs, the one failed longest ago is forgotten.
    def mark_failed(id : String, error : String) : Nil
      @mutex.synchronize do
        @list_of_running_ids.delete(id)
        if envelope = @all_envelopes[id]?
          envelope.mark_as_failed(error)
          @all_envelopes[id] = envelope
          @failed.delete(id)
          @failed[id] = envelope
          forget_oldest_past_the_cap(@failed)
        end
      end
    end

    # Re-enqueues a failed job for retry by its ID.
    #
    # Resets the job's status to Pending and places it back in the immediate
    # queue, taking out a copy of it still waiting there or in the scheduled
    # list.
    # If the job is not found in the failed set, this is a no-op. Raises
    # `PendingJobsLimitError` when `max_pending_jobs` jobs already wait; the
    # job then stays failed.
    def retry_failed(id : String) : Nil
      @mutex.synchronize do
        if envelope = @failed[id]?
          check_room_for_new_job(envelope)
          @failed.delete(id)
          envelope.status = JobEnvelope::Status::Pending
          forget_waiting_copy(id)
          @all_envelopes[id] = envelope
          @waiting_copy_by_id[id] = envelope
          queue = ensure_queue(envelope.queue)
          queue.push(envelope)
        end
      end
    end

    # Returns all jobs that have been marked as dead (exceeded max retries).
    def dead_jobs : Array(JobEnvelope)
      @mutex.synchronize do
        @dead.values.dup
      end
    end

    # Returns all tracked job envelopes across all states.
    def all_jobs : Array(JobEnvelope)
      @mutex.synchronize do
        @all_envelopes.values.dup
      end
    end

    # Marks a job as dead by its ID. Called when a job has exceeded its max
    # retries or cannot be deserialized. A copy of the job still waiting in
    # the scheduled list or its queue is taken out, so a dead job never runs
    # (docs/decisions/0063-a-dead-job-leaves-no-stored-copy.md).
    def mark_dead(id : String, error : String) : Nil
      @mutex.synchronize do
        if envelope = @all_envelopes[id]?
          envelope.mark_as_dead(error)
          store_dead(envelope)
        end
      end
    end

    # Records a dead job from the envelope the worker ran, keeping its
    # attempt count. A job that `close` removed while it ran stays removed.
    # A retry of it that `schedule` stored is taken out of the scheduled
    # list or its queue, so a dead job never runs, even when `schedule`
    # raised after storing it
    # (docs/decisions/0063-a-dead-job-leaves-no-stored-copy.md).
    def record_dead_job(envelope : JobEnvelope, error : String) : Nil
      @mutex.synchronize do
        envelope.mark_as_dead(error)
        store_dead(envelope)
      end
    end

    # Moves every scheduled job whose time has come into its queue.
    def promote_due_jobs : Nil
      @mutex.synchronize do
        promote_scheduled_jobs
      end
    end

    # Returns the number of scheduled jobs across all queues.
    def scheduled_size : Int32
      @mutex.synchronize do
        @scheduled.size.to_i32
      end
    end

    # Returns the number of completed jobs.
    def completed_size : Int32
      @mutex.synchronize do
        @completed.size.to_i32
      end
    end

    # Returns the number of failed jobs.
    def failed_size : Int32
      @mutex.synchronize do
        @failed.size.to_i32
      end
    end

    # Returns the number of dead jobs.
    def dead_size : Int32
      @mutex.synchronize do
        @dead.size.to_i32
      end
    end

    # Closes the adapter and cleans up resources.
    def close : Nil
      @mutex.synchronize do
        @queues.clear
        @scheduled.clear
        @completed.clear
        @failed.clear
        @dead.clear
        @all_envelopes.clear
        @list_of_running_ids.clear
        @waiting_copy_by_id.clear
      end
    end

    # `JobEnvelope` is a struct, so each changed copy is written back to
    # every collection that tracks it. A job no longer tracked (removed by
    # `close`) is left out. Call these inside `@mutex`.
    private def store_completed(envelope : JobEnvelope) : Nil
      @list_of_running_ids.delete(envelope.id)
      return unless @all_envelopes.has_key?(envelope.id)
      @all_envelopes[envelope.id] = envelope
      @completed.delete(envelope.id)
      @completed[envelope.id] = envelope
      @failed.delete(envelope.id)
      forget_oldest_past_the_cap(@completed)
    end

    private def store_dead(envelope : JobEnvelope) : Nil
      @list_of_running_ids.delete(envelope.id)
      forget_waiting_copy(envelope.id)
      return unless @all_envelopes.has_key?(envelope.id)
      @all_envelopes[envelope.id] = envelope
      @dead.delete(envelope.id)
      @dead[envelope.id] = envelope
      @failed.delete(envelope.id)
      forget_oldest_past_the_cap(@dead)
    end

    # Takes the copy of job *id* still waiting to run, if one waits, out of
    # the scheduled list or its queue. Call inside `@mutex`.
    private def forget_waiting_copy(id : String) : Nil
      if waiting = @waiting_copy_by_id.delete(id)
        forget_stored_copy(waiting)
      end
    end

    # Takes *envelope*, a copy waiting to run, out of the scheduled list, or
    # out of its queue when it was already promoted. *envelope* is the copy
    # the adapter stored (`@waiting_copy_by_id`), whose `scheduled_at` is the
    # time it was stored at; a caller's copy of the struct can hold another.
    # The scheduled list is sorted by `scheduled_at`, so a
    # binary search finds the first job at that time, and the walk over the
    # jobs that share it compares ids. When the copy is not in the scheduled
    # list its queue is scanned, whatever the clock says, so a copy promoted
    # before the wall clock stepped back is found too. Call inside `@mutex`.
    private def forget_stored_copy(envelope : JobEnvelope) : Nil
      if first_index = @scheduled.bsearch_index { |stored| stored.scheduled_at >= envelope.scheduled_at }
        index = first_index
        while index < @scheduled.size && @scheduled[index].scheduled_at == envelope.scheduled_at
          if @scheduled[index].id == envelope.id
            @scheduled.delete_at(index)
            return
          end
          index += 1
        end
      end

      if queue = @queues[envelope.queue]?
        if queued_index = queue.index { |queued| queued.id == envelope.id }
          queue.delete_at(queued_index)
        end
      end
    end

    # Drops the oldest entries of *finished* (completed, dead or failed jobs,
    # in the order they were recorded) until it holds `max_retained_jobs`, and
    # forgets each dropped job everywhere unless another of those collections
    # still holds it. The test of *finished* itself is always false, since the
    # job was just deleted from it; each of the other two is reached when the
    # public API puts one job in two collections, such as `mark_completed`
    # and then `mark_failed` or `mark_dead` on the same id. Call inside
    # `@mutex`.
    private def forget_oldest_past_the_cap(finished : Hash(String, JobEnvelope)) : Nil
      while finished.size > @max_retained_jobs
        oldest_id = finished.first_key
        finished.delete(oldest_id)
        next if @completed.has_key?(oldest_id) || @dead.has_key?(oldest_id) || @failed.has_key?(oldest_id)
        @all_envelopes.delete(oldest_id)
      end
    end

    # Raises `PendingJobsLimitError` when `max_pending_jobs` jobs already
    # wait, queued and scheduled together. A job `dequeue` handed out that
    # comes back (a worker's retry) is let in once and no longer counts as
    # running, so enqueueing the same pending job again is refused like a new
    # one. Call inside `@mutex`.
    private def check_room_for_new_job(envelope : JobEnvelope) : Nil
      if @list_of_running_ids.includes?(envelope.id)
        @list_of_running_ids.delete(envelope.id)
        return
      end
      pending_count = @scheduled.size + @queues.sum(0, &.last.size)
      return if pending_count < @max_pending_jobs
      raise PendingJobsLimitError.new(
        "The memory job adapter already holds #{@max_pending_jobs} pending jobs (max_pending_jobs), so it refused #{envelope.job_class} job #{envelope.id}"
      )
    end

    # The time `promote_scheduled_jobs` compares `scheduled_at` with: the wall
    # clock. A spec overrides it to step the clock.
    private def current_time : Time
      Time.utc
    end

    # Promotes any scheduled jobs that are now ready to run into their queues.
    private def promote_scheduled_jobs : Nil
      now = current_time
      promoted = [] of Int32

      @scheduled.each_with_index do |envelope, index|
        # Since scheduled is sorted by scheduled_at, we can stop early
        break if envelope.scheduled_at > now
        promoted << index

        queue = ensure_queue(envelope.queue)
        queue.push(envelope)
      end

      # Remove promoted jobs in reverse order to maintain indices
      promoted.reverse_each do |index|
        @scheduled.delete_at(index)
      end
    end

    # Returns the queue Deque for the given name, creating it if necessary.
    private def ensure_queue(name : String) : Deque(JobEnvelope)
      @queues[name] ||= Deque(JobEnvelope).new
    end
  end
end
