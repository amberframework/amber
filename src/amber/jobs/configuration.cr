module Amber::Jobs
  # Configuration settings for the background jobs system.
  #
  # This class holds all configurable options for job processing, including
  # the adapter type, queue names, worker count, polling interval, and
  # work-stealing behavior.
  #
  # ## Usage
  #
  # `Amber::Jobs.configuration` starts from the `jobs:` section of the
  # environment's settings file (and its `AMBER_JOBS_*` overrides):
  #
  # ```yaml
  # jobs:
  #   workers: 2
  #   queues: [critical, default]
  #   auto_start: true
  # ```
  #
  # Code can change it afterward, typically through `Amber::Server.configure`:
  #
  # ```
  # Amber::Server.configure do |app|
  #   app.jobs.adapter = :memory
  #   app.jobs.queues = ["default", "critical", "low"]
  #   app.jobs.workers = 2
  #   app.jobs.work_stealing_enabled = true
  #   app.jobs.polling_interval = 1.second
  # end
  # ```
  #
  # Or accessed directly:
  #
  # ```
  # config = Amber::Jobs.configuration
  # config.workers = 4
  # ```
  class Configuration
    # The adapter type for job queue storage.
    # Default: :memory
    property adapter : Symbol = :memory

    # The list of queue names to process, in priority order.
    # Workers will check queues in this order, processing the first available job.
    # Default: ["default"]
    property list_of_queues : Array(String) = ["default"]

    # The number of worker fibers to spawn.
    # Default: 1
    property number_of_workers : Int32 = 1

    # Whether idle web server instances should process background jobs.
    # When enabled, the web server spawns additional workers that only pick up
    # jobs when no HTTP requests are pending.
    # Default: false
    property? is_work_stealing_enabled : Bool = false

    # How frequently workers poll the queue adapter for available jobs.
    # Default: 1.second
    property polling_interval : Time::Span = 1.second

    # How frequently the scheduler checks for jobs ready to be promoted.
    # Default: 5.seconds
    property scheduler_interval : Time::Span = 5.seconds

    # Whether the jobs system should automatically start workers when
    # the Amber server starts.
    # Default: false
    property? is_auto_start_enabled : Bool = false

    # The most completed jobs, and separately the most dead jobs, the memory
    # adapter built from this configuration keeps (`jobs.max_retained_jobs`).
    # Default: `MemoryQueueAdapter::DEFAULT_MAX_RETAINED_JOBS` (1000)
    getter max_retained_jobs : UInt16 = MemoryQueueAdapter::DEFAULT_MAX_RETAINED_JOBS

    def initialize
    end

    # The `jobs.adapter` names Amber can build from settings. A custom adapter
    # is set in code with `Amber::Jobs.adapter = ...` instead.
    LIST_OF_SETTINGS_ADAPTER_NAMES = ["memory"]

    # Builds a configuration from the typed `jobs:` settings section.
    #
    # Raises `Amber::Exceptions::ConfigurationError` when a value cannot run:
    # fewer than one worker, a polling or scheduler interval that is not
    # positive, or an adapter name Amber does not know.
    def self.from_settings(jobs_settings : Amber::Configuration::JobsConfig) : self
      jobs_settings.validate!
      unless LIST_OF_SETTINGS_ADAPTER_NAMES.includes?(jobs_settings.adapter)
        raise Amber::Exceptions::ConfigurationError.new(
          "jobs.adapter #{jobs_settings.adapter.inspect} is unknown; available: " \
          "#{LIST_OF_SETTINGS_ADAPTER_NAMES.join(", ")}. Set a custom adapter in code " \
          "with `Amber::Jobs.adapter = ...` and leave jobs.adapter out of the settings."
        )
      end

      configuration = new
      configuration.adapter = jobs_settings.adapter_symbol
      configuration.list_of_queues = jobs_settings.queues.dup
      configuration.number_of_workers = jobs_settings.workers
      configuration.is_work_stealing_enabled = jobs_settings.work_stealing
      configuration.polling_interval = jobs_settings.polling_interval
      configuration.scheduler_interval = jobs_settings.scheduler_interval
      configuration.is_auto_start_enabled = jobs_settings.auto_start
      configuration.max_retained_jobs = jobs_settings.max_retained_jobs.to_i64
      configuration
    end

    # Sets how many completed jobs, and how many dead jobs, the memory adapter
    # keeps. Raises `Amber::Exceptions::ConfigurationError` below 1 or above
    # `MemoryQueueAdapter::MAX_RETAINED_JOBS_LIMIT`.
    def max_retained_jobs=(count : Int64) : UInt16
      @max_retained_jobs = Amber::Configuration::JobsConfig.check_max_retained_jobs!(count)
    end

    # Convenience setter that accepts an array of strings for queue names.
    def queues=(list_of_queues : Array(String))
      @list_of_queues = list_of_queues
    end

    # Convenience getter that returns queue names.
    def queues : Array(String)
      @list_of_queues
    end

    # Convenience setter for number of workers.
    def workers=(count : Int32)
      @number_of_workers = count
    end

    # Convenience getter for number of workers.
    def workers : Int32
      @number_of_workers
    end

    # Convenience setter for work stealing.
    def work_stealing_enabled=(value : Bool)
      @is_work_stealing_enabled = value
    end

    # Convenience getter for work stealing.
    def work_stealing_enabled? : Bool
      @is_work_stealing_enabled
    end
  end
end
