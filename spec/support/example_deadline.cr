# Ends the spec run, with a message naming the example, when one example
# runs past `ExampleDeadline::LIMIT`: an example that waits forever (a
# lost wakeup, a mutation under test) then fails the run at once instead
# of stalling it until an outer time cap kills it without a word.
#
# The watch runs on a thread of its own where execution contexts exist
# (Crystal 1.22 on), so an example that never yields its thread is caught
# too; on older Crystal it is a fiber, which catches examples that wait.
module ExampleDeadline
  LIMIT = 90.seconds

  @@lock = Mutex.new
  @@current : {String, Time::Instant}? = nil
  @@is_watching = false

  # Runs *example* under the deadline.
  def self.run(example : Spec::Example::Procsy) : Nil
    item = example.example
    @@lock.synchronize do
      @@current = {"#{item.description} (#{item.file}:#{item.line})", Time.instant}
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
