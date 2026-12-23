require "../spec_helper"

private EXAMPLE_DEADLINE_FIXTURE = "spec/fixtures/example_deadline/hang.cr"

# How long the parent waits for the fixture program to end on its own,
# well past the largest limit these examples give it (3 s, checked once a
# second), before it stops the program and fails.
private FIXTURE_RUN_WAIT = 30.seconds

private record FixtureRun, exit_code : Int32, output : String, error : String, elapsed : Time::Span

private EXAMPLE_DEADLINE_FIXTURE_BINARY = File.join(Dir.tempdir, "amber_example_deadline_fixture_#{Process.pid}")

# The flags that select execution contexts when this suite was built with
# them, so the fixture's deadline watch runs the way the suite's does.
private EXAMPLE_DEADLINE_FIXTURE_FLAGS = {% if flag?(:execution_context) %} ["-Dpreview_mt", "-Dexecution_context"] {% else %} [] of String {% end %}

Spec.after_suite { File.delete?(EXAMPLE_DEADLINE_FIXTURE_BINARY) }

# Builds the fixture program once per spec run.
private def example_deadline_fixture : String
  path = EXAMPLE_DEADLINE_FIXTURE_BINARY
  unless File.exists?(path)
    build_output = IO::Memory.new
    arguments = ["build", "--no-debug"] + EXAMPLE_DEADLINE_FIXTURE_FLAGS + [EXAMPLE_DEADLINE_FIXTURE, "-o", path]
    status = Process.run(FixtureCompiler.executable, arguments, output: build_output, error: build_output)
    raise "the example deadline fixture did not build: #{build_output}" unless status.success?
  end
  path
end

# Runs the fixture program with the deadline limit set to *limit* (the
# text of AMBER_SPEC_EXAMPLE_DEADLINE_SECONDS) and its first example hanging
# when *is_hanging*, its file allowing *allowed_seconds* when given; fails when the program is still running after
# `FIXTURE_RUN_WAIT`.
private def run_example_deadline_fixture(limit : String, is_hanging : Bool, allowed_seconds : String? = nil) : FixtureRun
  output = IO::Memory.new
  error = IO::Memory.new
  environment = {
    "AMBER_SPEC_EXAMPLE_DEADLINE_SECONDS" => limit,
    "EXAMPLE_DEADLINE_FIXTURE"            => is_hanging ? "hang" : "return",
    "EXAMPLE_DEADLINE_FIXTURE_ALLOW"      => allowed_seconds,
  }
  fixture = example_deadline_fixture # built before the clock starts
  started_at = Time.instant
  process = Process.new(fixture, ["--no-color"], env: environment, output: output, error: error)
  exited = Channel(Process::Status).new(1)
  spawn { exited.send(process.wait) }
  select
  when status = exited.receive
    FixtureRun.new(status.exit_code, output.to_s, error.to_s, Time.instant - started_at)
  when timeout(FIXTURE_RUN_WAIT)
    process.terminate(graceful: false)
    fail "the fixture spec program was still running #{FIXTURE_RUN_WAIT.total_seconds.to_i} s after it started " \
         "(limit #{limit}); the per-example deadline never ended it"
  end
end

# The line the guard prints for the fixture's hanging example under a
# *seconds* limit.
private def timed_out_line(seconds : UInt32) : String
  source = File.expand_path(EXAMPLE_DEADLINE_FIXTURE)
  line = File.read_lines(source).index!(&.includes?(%(it "waits on a channel nobody sends to"))) + 1
  "Example timed out after #{seconds} s (per-example deadline): waits on a channel nobody sends to (#{source}:#{line})"
end

private def refusal(value : String) : String
  "AMBER_SPEC_EXAMPLE_DEADLINE_SECONDS must be a positive whole number of seconds, got #{value}"
end

describe ExampleDeadline do
  describe "a spec program whose example waits on a receive nobody sends to" do
    it "ends the run at the deadline with the line naming that example, and exit status 1" do
      run = run_example_deadline_fixture("2", is_hanging: true)

      run.exit_code.should eq 1
      run.error.lines.should contain timed_out_line(2_u32)
      run.output.should_not contain "the second example ran"
      run.elapsed.should be >= 2.seconds
    end

    it "waits out the longer limit a file allows itself with ExampleDeadline.allow" do
      run = run_example_deadline_fixture("1", is_hanging: true, allowed_seconds: "3")

      run.exit_code.should eq 1
      run.error.lines.should contain timed_out_line(3_u32)
      run.elapsed.should be >= 3.seconds
    end

    context "at the boundary: a 1 s limit, the smallest" do
      it "ends the hanging example after 1 s" do
        run = run_example_deadline_fixture("1", is_hanging: true)

        run.exit_code.should eq 1
        run.error.lines.should contain timed_out_line(1_u32)
        run.elapsed.should be >= 1.second
      end

      it "lets examples that return within it run to the end" do
        run = run_example_deadline_fixture("1", is_hanging: false)

        run.exit_code.should eq 0
        run.output.should contain "the second example ran"
        run.output.should contain "2 examples, 0 failures, 0 errors, 0 pending"
      end
    end

    context "just past the boundary: a 0 s limit" do
      it "stops the run before any example, naming the setting and the value" do
        run = run_example_deadline_fixture("0", is_hanging: false)

        run.exit_code.should eq 1
        run.error.lines.should contain refusal("0")
        run.output.should_not contain "examples,"
      end
    end
  end

  describe ".limit_from" do
    it "reads a whole number of seconds, and gives 300 s when the setting is not set" do
      ExampleDeadline.limit_from("120").should eq 120.seconds
      ExampleDeadline.limit_from(nil).should eq ExampleDeadline::DEFAULT_LIMIT
      ExampleDeadline::DEFAULT_LIMIT.should eq 300.seconds
    end

    context "at the boundary: 1 s and UInt32::MAX seconds" do
      it "accepts both" do
        ExampleDeadline.limit_from("1").should eq 1.second
        ExampleDeadline.limit_from(UInt32::MAX.to_s).should eq UInt32::MAX.seconds
      end
    end

    context "just past the boundary: 0, one above UInt32::MAX, and values that are not whole numbers" do
      it "refuses each, naming the setting and the value" do
        ["0", (UInt32::MAX.to_u64 + 1).to_s, "-1", "1.5", "abc", "", " 5"].each do |value|
          expect_raises(ArgumentError, refusal(value)) { ExampleDeadline.limit_from(value) }
        end
      end
    end
  end

  describe ".allow" do
    it "raises the calling file's limit above the run's, and leaves every other file the run's" do
      run_limit = ExampleDeadline.limit_for("spec/no_such_file_spec.cr")
      ExampleDeadline.allow(run_limit + 120.seconds, "spec/allowed_for_this_example_spec.cr")

      ExampleDeadline.limit_for("spec/allowed_for_this_example_spec.cr").should eq run_limit + 120.seconds
      ExampleDeadline.limit_for("spec/no_such_file_spec.cr").should eq run_limit
    end

    it "keeps the run's limit for a file that allows less than the run's" do
      run_limit = ExampleDeadline.limit_for("spec/no_such_file_spec.cr")
      ExampleDeadline.allow(run_limit - 1.second, "spec/allowed_less_spec.cr")

      ExampleDeadline.limit_for("spec/allowed_less_spec.cr").should eq run_limit
    end

    context "at the boundary: one nanosecond, the smallest positive span" do
      it "accepts it, and the file keeps the run's larger limit" do
        ExampleDeadline.allow(1.nanosecond, "spec/allowed_one_nanosecond_spec.cr")

        ExampleDeadline.limit_for("spec/allowed_one_nanosecond_spec.cr").should eq ExampleDeadline.limit_for("spec/no_such_file_spec.cr")
      end
    end

    context "just past the boundary: zero and negative spans" do
      it "refuses each, naming the span" do
        [Time::Span.zero, -1.second].each do |limit|
          expect_raises(ArgumentError, "ExampleDeadline.allow needs a positive span, got #{limit}") do
            ExampleDeadline.allow(limit, "spec/refused_limit_spec.cr")
          end
          ExampleDeadline.limit_for("spec/refused_limit_spec.cr").should eq ExampleDeadline.limit_for(__FILE__)
        end
      end
    end
  end
end
