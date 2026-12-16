require "./jobs/job_envelope"
require "./jobs/queue_adapter"
require "./jobs/memory_queue_adapter"
require "./jobs/configuration"
require "./jobs/scheduler"
require "./jobs/worker"
require "./jobs/job"

module Amber::Jobs
  Log = ::Log.for(self)

  # The largest exponent the default retry backoff uses: 2^20 seconds, about
  # 12 days. Attempt 20 and every later attempt wait that long.
  MAX_BACKOFF_EXPONENT = 20

  # The global job registry maps job class names to deserialization procs.
  # Jobs register themselves using the `Amber::Jobs.register` macro.
  @@job_registry = Hash(String, Proc(String, Job)).new

  # Retry policies are registered beside deserializers so a worker can honor
  # the concrete job class's `retry_backoff` after reading an envelope.
  @@retry_backoff_registry = Hash(String, Proc(Int32, Time::Span)).new

  # The singleton queue adapter instance.
  @@adapter : QueueAdapter?

  # The singleton configuration instance.
  @@configuration : Configuration?

  # The list of active workers.
  @@list_of_workers = Array(Worker).new

  # The scheduler instance.
  @@scheduler : Scheduler?

  # Whether `start` has run without a matching `stop`.
  @@is_running = false

  # Guards `start`, `stop` and the running state, which may be reached from
  # more than one thread under `-Dpreview_mt`.
  @@lifecycle_mutex = Mutex.new

  # Returns the current queue adapter, creating a default MemoryQueueAdapter if none is set.
  def self.adapter : QueueAdapter
    @@adapter ||= build_adapter(configuration)
  end

  # Sets the queue adapter instance directly.
  def self.adapter=(adapter : QueueAdapter)
    @@adapter = adapter
  end

  # Returns the current configuration. On first read it is built from the
  # `jobs:` section of the application settings (with any `AMBER_JOBS_*`
  # overrides), so code that changes it afterward, such as a
  # `Amber::Server.configure` block, takes precedence over the YAML.
  # `Amber::Environment::Settings#app_config=` builds it again when the
  # config it is given has jobs settings; `AMBER_JOBS_*` variables do not
  # apply to a config assigned that way.
  def self.configuration : Configuration
    @@configuration ||= Configuration.from_settings(Amber.settings.jobs_v2)
  end

  # Sets the configuration directly. Setting `nil` makes the next read build
  # it from the application settings again. `Amber.settings.jobs` returns
  # whatever this holds.
  def self.configuration=(config : Configuration?)
    @@configuration = config
  end

  # Yields the configuration for modification.
  def self.configure(&)
    yield configuration
  end

  # Registers a job class for deserialization.
  #
  # This must be called for each job class so the worker can reconstruct
  # the job instance from its serialized JSON payload.
  #
  # ## Usage
  #
  # ```
  # Amber::Jobs.register(MyJob)
  # ```
  #
  # The job is registered under its fully qualified name (`Billing::ChargeJob`
  # for a `ChargeJob` registered inside `module Billing`), which is the name
  # `Job#enqueue` records in the envelope.
  macro register(job_class)
    Amber::Jobs.register_job({{job_class}}.name) do |payload|
      {{job_class}}.from_json(payload).as(Amber::Jobs::Job)
    end

    Amber::Jobs.register_retry_backoff({{job_class}}.name) do |attempt|
      {{job_class}}.retry_backoff(attempt)
    end
  end

  # Registers a job class with a deserialization proc.
  # This is the runtime method called by the `register` macro.
  def self.register_job(class_name : String, &block : String -> Job)
    @@job_registry[class_name] = block
  end

  # Registers the retry policy for a job class. This is called by `register`.
  def self.register_retry_backoff(class_name : String, &block : Int32 -> Time::Span)
    @@retry_backoff_registry[class_name] = block
  end

  # Returns a registered job's retry delay, or Amber's exponential default
  # when an older/manual registry entry did not register a policy.
  def self.retry_backoff(class_name : String, attempt : Int32) : Time::Span
    if policy = @@retry_backoff_registry[class_name]?
      policy.call(attempt)
    else
      exponential_backoff(attempt)
    end
  end

  # Amber's default retry delay: 2^attempt seconds, with the exponent kept
  # between 0 and `MAX_BACKOFF_EXPONENT`.
  def self.exponential_backoff(attempt : Int32) : Time::Span
    exponent = attempt.clamp(0, MAX_BACKOFF_EXPONENT)
    (2_i64 ** exponent).seconds
  end

  # Deserializes a job from its class name and JSON payload.
  # Returns nil if the job class is not registered.
  def self.deserialize(class_name : String, payload : String) : Job?
    factory = @@job_registry[class_name]?
    return nil unless factory

    begin
      factory.call(payload)
    rescue ex
      Log.error(exception: ex) { "Failed to deserialize job: #{class_name}" }
      nil
    end
  end

  # Starts the background jobs system.
  #
  # Spawns the configured number of workers and starts the scheduler.
  # `Amber::Server#start` calls it through `auto_start` when
  # `is_auto_start_enabled` is true in the configuration (`jobs.auto_start`
  # in the YAML). Calling it while the system is running does nothing.
  #
  # Raises the error that stopped it: for example
  # `Amber::Exceptions::ConfigurationError` when the settings cannot run
  # (`jobs.workers: 0`), `ArgumentError` when `configuration.adapter` names
  # an adapter Amber cannot build, or whatever a custom adapter, worker or
  # scheduler raises. The system then stays stopped, with no worker left
  # running, so a later `start` with a valid configuration starts it.
  def self.start : Nil
    @@lifecycle_mutex.synchronize do
      start_unless_running
    end
  end

  private def self.start_unless_running : Nil
    return if @@is_running
    config = configuration

    begin
      start_workers_and_scheduler(config)
    rescue ex
      # Stop whatever started before the failure, then report it.
      stop_workers_and_scheduler
      raise ex
    end
    # Marked running only once everything started, so a failed start
    # leaves `running?` false.
    @@is_running = true

    Log.info { "Background jobs system started with #{@@list_of_workers.size} worker(s)" }
  end

  private def self.start_workers_and_scheduler(config : Configuration) : Nil
    # Start workers
    config.number_of_workers.times do
      worker = Worker.new(
        adapter: adapter,
        list_of_queues: config.list_of_queues,
        polling_interval: config.polling_interval,
      )
      worker.start
      @@list_of_workers << worker
    end

    # Start work-stealing workers if enabled
    if config.is_work_stealing_enabled?
      stealing_worker = Worker.new(
        adapter: adapter,
        list_of_queues: config.list_of_queues,
        polling_interval: config.polling_interval,
        idle_only: true,
      )
      stealing_worker.start
      @@list_of_workers << stealing_worker
    end

    # Start the scheduler
    @@scheduler = Scheduler.new(
      adapter: adapter,
      interval: config.scheduler_interval,
    )
    @@scheduler.try(&.start)
  end

  # Call inside `@@lifecycle_mutex`.
  private def self.stop_workers_and_scheduler : Nil
    @@list_of_workers.each(&.stop)
    @@list_of_workers.clear
    @@scheduler.try(&.stop)
    @@scheduler = nil
  end

  # Starts the background jobs system when the configuration enables auto
  # start. `Amber::Server#start` calls this before it takes requests.
  def self.auto_start : Nil
    start if configuration.is_auto_start_enabled?
  end

  # Returns true between `start` and `stop`.
  def self.running? : Bool
    @@lifecycle_mutex.synchronize do
      @@is_running
    end
  end

  # Returns how many workers `start` started, work-stealing worker included.
  def self.number_of_running_workers : Int32
    @@lifecycle_mutex.synchronize do
      @@list_of_workers.size
    end
  end

  # Stops all workers and the scheduler.
  def self.stop : Nil
    @@lifecycle_mutex.synchronize do
      stop_workers_and_scheduler
      @@is_running = false
    end

    Log.info { "Background jobs system stopped" }
  end

  # Resets the jobs system state. Primarily useful for testing.
  def self.reset : Nil
    stop
    @@adapter = nil
    @@configuration = nil
    @@job_registry.clear
    @@retry_backoff_registry.clear
  end

  # Builds the adapter *config* names: a `MemoryQueueAdapter` keeping
  # `config.max_retained_jobs` completed and dead jobs for `:memory`. Raises
  # `ArgumentError` for any other adapter name; set a custom adapter with
  # `Amber::Jobs.adapter=`.
  def self.build_adapter(config : Configuration) : QueueAdapter
    case config.adapter
    when :memory
      MemoryQueueAdapter.new(config.max_retained_jobs)
    else
      raise ArgumentError.new(
        "Unknown jobs queue adapter: #{config.adapter}. " \
        "Available: :memory. Register custom adapters by setting " \
        "Amber::Jobs.adapter directly."
      )
    end
  end
end
