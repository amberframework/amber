# Standalone program compiled by spec/amber/jobs/queue_adapter_spec.cr.
#
# It defines a custom queue adapter that implements only the abstract methods
# of `Amber::Jobs::QueueAdapter` (no `mark_dead`, which is optional) and hands
# it to a worker and a scheduler. Both must compile against any such adapter
# (issue #1565, item 1).
require "../../../src/amber"

class CustomQueueAdapter < Amber::Jobs::QueueAdapter
  def enqueue(envelope : Amber::Jobs::JobEnvelope) : Nil
  end

  def dequeue(queue : String) : Amber::Jobs::JobEnvelope?
    nil
  end

  def schedule(envelope : Amber::Jobs::JobEnvelope, at : Time) : Nil
  end

  def promote_due_jobs : Nil
  end

  def size(queue : String) : Int32
    0
  end

  def clear(queue : String) : Nil
  end

  def mark_completed(id : String) : Nil
  end

  def mark_failed(id : String, error : String) : Nil
  end

  def retry_failed(id : String) : Nil
  end

  def dead_jobs : Array(Amber::Jobs::JobEnvelope)
    [] of Amber::Jobs::JobEnvelope
  end

  def all_jobs : Array(Amber::Jobs::JobEnvelope)
    [] of Amber::Jobs::JobEnvelope
  end
end

Amber::Jobs::Worker.new(adapter: CustomQueueAdapter.new).process_next_job
Amber::Jobs::Scheduler.new(adapter: CustomQueueAdapter.new).tick
