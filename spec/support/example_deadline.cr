require "spec"

# Ends the spec run, with a message naming the example, when any example
# runs past its deadline: an example that waits forever (a lost wakeup, a
# receive nobody sends to, a mutation under test) then fails the run at once
# instead of stalling it until an outer time cap kills it without a word.
#
# Every example of every spec file is watched. The limit is `DEFAULT_LIMIT`
# (300 s, well above the slowest example on a loaded CI runner);
# `AMBER_SPEC_EXAMPLE_DEADLINE_SECONDS` sets it for one run, and a spec file
# whose examples legitimately take longer raises it for that file alone with
# `ExampleDeadline.allow(<span>, __FILE__)` below its requires. A file's
# examples run under the larger of the two.
#
# The watch runs on a thread of its own where execution contexts exist
# (Crystal 1.22 on), so an example that never yields its thread is caught
# too; on older Crystal it is a fiber, which catches examples that wait.
module ExampleDeadline
  DEFAULT_LIMIT = 300.seconds
  LIMIT_SETTING = "AMBER_SPEC_EXAMPLE_DEADLINE_SECONDS"

  @@lock = Mutex.new
  @@limit : Time::Span = DEFAULT_LIMIT
  @@current : {Spec::Example, Time::Span, Time::Instant}? = nil
  @@is_watching = false
  @@limit_for_file = {} of String => Time::Span

  # The limit *value* (the text of `AMBER_SPEC_EXAMPLE_DEADLINE_SECONDS`)
  # names: `DEFAULT_LIMIT` when it is not set, otherwise that many seconds.
  # Raises `ArgumentError` unless *value* is a whole number of seconds from 1
  # to `UInt32::MAX`.
  def self.limit_from(value : String?) : Time::Span
    return DEFAULT_LIMIT if value.nil?
    seconds = value.to_u32?(whitespace: false)
    unless seconds && seconds > 0
      raise ArgumentError.new("#{LIMIT_SETTING} must be a positive whole number of seconds, got #{value}")
    end
    seconds.seconds
  end

  # Sets the limit for the run from `AMBER_SPEC_EXAMPLE_DEADLINE_SECONDS`;
  # a value it cannot use stops the run before any example, with the reason
  # on standard error and exit status 1.
  def self.limit_from_environment : Nil
    @@limit = limit_from(ENV[LIMIT_SETTING]?)
  rescue error : ArgumentError
    STDERR.puts error.message
    exit 1
  end

  # Raises the limit of the spec file that calls it to *limit*, for a file
  # whose examples legitimately run longer; a run limit set higher still
  # wins (`limit_for`). A
  # `__FILE__` default is the calling file. Raises `ArgumentError` unless
  # *limit* is positive.
  def self.allow(limit : Time::Span, file : String = __FILE__) : Nil
    raise ArgumentError.new("ExampleDeadline.allow needs a positive span, got #{limit}") unless limit.positive?
    @@lock.synchronize { @@limit_for_file[file] = limit }
  end

  # The limit the examples of *file* run under: the larger of its own from
  # `allow` and the run's.
  def self.limit_for(file : String) : Time::Span
    @@lock.synchronize do
      allowed = @@limit_for_file[file]?
      allowed && allowed > @@limit ? allowed : @@limit
    end
  end

  # Runs *example* under its file's deadline.
  def self.run(example : Spec::Example::Procsy) : Nil
    running_example = example.example
    limit = limit_for(running_example.file)
    @@lock.synchronize do
      @@current = {running_example, limit, Time.instant}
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
      running_example, limit, started_at = current
      next if Time.instant - started_at < limit
      STDOUT.flush
      STDERR.puts "\nExample timed out after #{limit.total_seconds.to_i} s (per-example deadline): " \
                  "#{running_example.description} (#{running_example.file}:#{running_example.line})"
      STDERR.flush
      LibC._exit(1)
    end
  end
end

ExampleDeadline.limit_from_environment
Spec.around_each { |example| ExampleDeadline.run(example) }
