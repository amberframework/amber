require "../../spec_helper"

# Type-checks a standalone program in a child process with
# `build --no-codegen`, so a compile error in the program fails this example
# instead of the whole suite. The compiler comes from
# `FixtureCompiler.executable` (spec/support/fixture_compiler.cr).
private def type_check_fixture(name : String) : {Process::Status, String}
  fixture_path = File.expand_path("../../fixtures/compile/#{name}", __DIR__)
  compiler_output = IO::Memory.new
  status = Process.run(
    FixtureCompiler.executable,
    ["build", "--no-codegen", "--no-color", fixture_path],
    output: compiler_output,
    error: compiler_output,
  )
  {status, compiler_output.to_s}
end

# Implements only the abstract methods, so `mark_dead` and `record_dead_job`
# are the defaults, and keeps what reaches `mark_failed`.
private class AdapterWithoutDeadSet < Amber::Jobs::QueueAdapter
  getter list_of_failures = [] of {String, String}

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
    @list_of_failures << {id, error}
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

# Keeps dead jobs in a list of its own.
private class AdapterWithDeadSet < AdapterWithoutDeadSet
  getter list_of_dead = [] of {String, String}

  def mark_dead(id : String, error : String) : Nil
    @list_of_dead << {id, error}
  end
end

describe Amber::Jobs::QueueAdapter do
  describe "#mark_dead" do
    it "records the job as failed, with its error, in an adapter that has no dead set" do
      adapter = AdapterWithoutDeadSet.new

      adapter.mark_dead("job-1", "Max retries exceeded")

      adapter.list_of_failures.should eq([{"job-1", "Max retries exceeded"}])
    end

    context "at the boundary: record_dead_job, the default that calls it" do
      it "records the envelope's job as failed" do
        adapter = AdapterWithoutDeadSet.new
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "AnyJob", payload: "{}")

        adapter.record_dead_job(envelope, "Max retries exceeded")

        adapter.list_of_failures.should eq([{envelope.id, "Max retries exceeded"}])
      end
    end

    context "just past the boundary: an adapter with its own mark_dead" do
      it "keeps the dead job out of the failed jobs" do
        adapter = AdapterWithDeadSet.new
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "AnyJob", payload: "{}")

        adapter.record_dead_job(envelope, "Max retries exceeded")

        adapter.list_of_dead.should eq([{envelope.id, "Max retries exceeded"}])
        adapter.list_of_failures.should be_empty
      end
    end
  end

  it "lets a worker and a scheduler compile against a custom adapter that implements only the abstract methods" do
    status, compiler_output = type_check_fixture("custom_queue_adapter_without_mark_dead.cr")

    status.success?.should be_true, failure_message: compiler_output
    compiler_output.should_not contain("Warning")
  end

  it "rejects a custom adapter that does not implement promote_due_jobs" do
    status, compiler_output = type_check_fixture("custom_queue_adapter_without_promote_due_jobs.cr")

    status.success?.should be_false
    compiler_output.should contain("abstract `def Amber::Jobs::QueueAdapter#promote_due_jobs()` must be implemented by CustomQueueAdapter")
  end
end
