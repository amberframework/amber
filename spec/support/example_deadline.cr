# Ends the spec run, with a message naming the example, when one example
# of a file that opted in runs past `ExampleDeadline::LIMIT`: an example
# that waits forever (a lost wakeup, a mutation under test) then fails the
# run at once instead of stalling it until an outer time cap kills it
# without a word.
#
# A spec file opts in with `ExampleDeadline.cover_this_file` below its
# requires: the HTTP/2 inline-tunnel and race specs, whose examples each
# take seconds and whose mutations hang. Examples of every other file run
# with no limit, so a legitimately long one (an HTTP/1.1 fuzz run) is
# left to finish.
#
# The watch runs on a thread of its own where execution contexts exist
# (Crystal 1.22 on), so an example that never yields its thread is caught
# too; on older Crystal it is a fiber, which catches examples that wait.
module ExampleDeadline
  LIMIT = 90.seconds

  @@lock = Mutex.new
  @@current : {String, Time::Instant}? = nil
  @@is_watching = false
  @@list_of_covered_files = Set(String).new

  # Puts the examples of the spec file that calls it under the deadline.
  def self.cover_this_file(file : String = __FILE__) : Nil
    @@lock.synchronize { @@list_of_covered_files << file }
  end

  # Runs *example*, under the deadline when its file opted in.
  def self.run(example : Spec::Example::Procsy) : Nil
    running_example = example.example
    is_covered = @@lock.synchronize { @@list_of_covered_files.includes?(running_example.file) }
    return example.run unless is_covered
    @@lock.synchronize do
      @@current = {"#{running_example.description} (#{running_example.file}:#{running_example.line})", Time.instant}
      start_watching unless @@is_watching
      @@is_watching = true
    end
    begin
      example.run
    ensure
      @@lock.synchronize { @@current = nil }
    end
  end

  private def self.start_watching : Nil
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      Fiber::ExecutionContext::Isolated.new("example deadline") { watch }
    {% else %}
      spawn(name: "example deadline") { watch }
    {% end %}
  end

  private def self.watch : Nil
    loop do
      sleep 1.second
      current = @@lock.synchronize { @@current }
      next unless current
      description, started_at = current
      next if Time.instant - started_at < LIMIT
      STDOUT.flush
      STDERR.puts "\nExample timed out after #{LIMIT.total_seconds.to_i} s (per-example deadline): #{description}"
      STDERR.flush
      LibC._exit(1)
    end
  end
end

Spec.around_each { |example| ExampleDeadline.run(example) }
