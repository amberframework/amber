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

describe Amber::Jobs::QueueAdapter do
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
