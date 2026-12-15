require "../../spec_helper"

private def jobs_settings_from_yaml(jobs_yaml : String) : Amber::Configuration::JobsConfig
  Amber::Configuration::AppConfig.from_yaml("jobs:\n#{jobs_yaml}").jobs
end

# Runs the block with the application settings backed by `app_config` and no
# jobs configuration built yet, then puts the originals back so other specs
# see what they expect.
private def with_jobs_settings(app_config : Amber::Configuration::AppConfig, &) : Nil
  app_config_before = Amber.settings.to_app_config
  configuration_before = Amber::Jobs.configuration
  adapter_before = Amber::Jobs.adapter
  Amber.settings.app_config = app_config
  Amber::Jobs.configuration = nil
  Amber::Jobs.adapter = Amber::Jobs::MemoryQueueAdapter.new
  begin
    yield
  ensure
    Amber::Jobs.stop
    Amber.settings.app_config = app_config_before
    Amber::Jobs.configuration = configuration_before
    Amber::Jobs.adapter = adapter_before
  end
end

describe "Amber::Jobs::Configuration.from_settings" do
  it "copies every jobs: setting from the YAML" do
    jobs_settings = jobs_settings_from_yaml(<<-YAML)
      adapter: memory
      queues: [critical, default]
      workers: 4
      work_stealing: true
      polling_interval_seconds: 0.5
      scheduler_interval_seconds: 2.0
      auto_start: true
    YAML

    configuration = Amber::Jobs::Configuration.from_settings(jobs_settings)

    configuration.adapter.should eq(:memory)
    configuration.queues.should eq(["critical", "default"])
    configuration.workers.should eq(4)
    configuration.work_stealing_enabled?.should be_true
    configuration.polling_interval.should eq(500.milliseconds)
    configuration.scheduler_interval.should eq(2.seconds)
    configuration.is_auto_start_enabled?.should be_true
  end
end

describe "Amber::Environment::Settings#app_config=" do
  it "rebuilds the jobs configuration from the new jobs: section, also on a separate Settings" do
    configuration_before = Amber::Jobs.configuration
    begin
      settings = Amber::Environment::Settings.new
      settings.app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  adapter: \"memory\"\n  workers: 4\n  auto_start: true\n")

      Amber::Jobs.configuration.workers.should eq(4)
      Amber::Jobs.configuration.is_auto_start_enabled?.should be_true
      settings.jobs.should be(Amber::Jobs.configuration)
    ensure
      Amber::Jobs.configuration = configuration_before
    end
  end

  it "leaves the jobs configuration as it is when the config has no jobs: section" do
    configuration_before = Amber::Jobs.configuration
    begin
      configuration_set_in_code = Amber::Jobs::Configuration.new
      configuration_set_in_code.workers = 7
      configuration_set_in_code.is_auto_start_enabled = true
      Amber::Jobs.configuration = configuration_set_in_code

      settings = Amber::Environment::Settings.new
      settings.app_config = Amber::Configuration::AppConfig.from_yaml("server:\n  port: 9\n")
      settings.server.port.should eq(9)
      Amber::Jobs.configuration.should be(configuration_set_in_code)

      settings.app_config = Amber::Configuration::AppConfig.new
      Amber::Jobs.configuration.should be(configuration_set_in_code)
      Amber::Jobs.configuration.workers.should eq(7)
      Amber::Jobs.configuration.is_auto_start_enabled?.should be_true
    ensure
      Amber::Jobs.configuration = configuration_before
    end
  end

  it "uses a jobs: section that spells out the defaults, and jobs values set in code" do
    configuration_before = Amber::Jobs.configuration
    begin
      configuration_set_in_code = Amber::Jobs::Configuration.new
      configuration_set_in_code.workers = 7
      Amber::Jobs.configuration = configuration_set_in_code
      settings = Amber::Environment::Settings.new
      settings.app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  workers: 1\n")
      Amber::Jobs.configuration.workers.should eq(1)

      app_config = Amber::Configuration::AppConfig.new
      app_config.jobs.workers = 3
      settings.app_config = app_config
      Amber::Jobs.configuration.workers.should eq(3)
    ensure
      Amber::Jobs.configuration = configuration_before
    end
  end

  it "does not apply AMBER_JOBS_* to a config assigned in code" do
    configuration_before = Amber::Jobs.configuration
    ENV["AMBER_JOBS_WORKERS"] = "9"
    begin
      Amber::Environment::Settings.new.app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  workers: 2\n")
      Amber::Jobs.configuration.workers.should eq(2)
    ensure
      ENV.delete("AMBER_JOBS_WORKERS")
      Amber::Jobs.configuration = configuration_before
    end
  end

  it "keeps the settings and the jobs configuration when the jobs: section cannot run" do
    configuration_before = Amber::Jobs.configuration
    settings = Amber::Environment::Settings.new
    app_config_before = settings.to_app_config

    expect_raises(Amber::Exceptions::ConfigurationError, /jobs.workers/) do
      settings.app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  workers: 0\n")
    end

    settings.to_app_config.should be(app_config_before)
    Amber::Jobs.configuration.should be(configuration_before)
  end
end

describe "Amber::Environment::Loader#settings" do
  it "leaves a jobs configuration set in code alone when a settings file loads" do
    configuration_before = Amber::Jobs.configuration
    begin
      configuration_set_in_code = Amber::Jobs::Configuration.new
      Amber::Jobs.configuration = configuration_set_in_code

      Amber::Environment::Loader.new(:v2_minimal, "./spec/support/config/").settings

      Amber::Jobs.configuration.should be(configuration_set_in_code)
    ensure
      Amber::Jobs.configuration = configuration_before
    end
  end
end

describe "Amber::Environment::Settings#jobs" do
  it "returns the configuration the jobs system runs with, after it is replaced" do
    configuration_before = Amber::Jobs.configuration
    begin
      Amber.settings.jobs
      replacement = Amber::Jobs::Configuration.new
      Amber::Jobs.configuration = replacement

      Amber.settings.jobs.should be(replacement)
    ensure
      Amber::Jobs.configuration = configuration_before
    end
  end
end

describe "Amber::Jobs.configuration" do
  it "starts from the jobs: section of the application settings" do
    app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  workers: 4\n  auto_start: true\n")

    with_jobs_settings(app_config) do
      Amber::Jobs.configuration.workers.should eq(4)
      Amber::Jobs.configuration.is_auto_start_enabled?.should be_true
    end
  end

  it "keeps a change made in code after it was built from the settings" do
    app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  workers: 4\n")

    with_jobs_settings(app_config) do
      Amber::Jobs.configure { |configuration| configuration.workers = 2 }

      Amber::Jobs.configuration.workers.should eq(2)
    end
  end
end

describe "Amber::Jobs.auto_start" do
  it "leaves the jobs system stopped when jobs.auto_start is false" do
    app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  auto_start: false\n")

    with_jobs_settings(app_config) do
      Amber::Jobs.auto_start

      Amber::Jobs.running?.should be_false
    end
  end

  it "starts the configured workers when jobs.auto_start is true" do
    app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  auto_start: true\n  workers: 2\n  polling_interval_seconds: 0.05\n")

    with_jobs_settings(app_config) do
      Amber::Jobs.auto_start

      Amber::Jobs.running?.should be_true
      Amber::Jobs.number_of_running_workers.should eq(2)
    end
  end
end

private class ListenerStepReached < Exception
end

# Runs `start` up to the point where it binds its port, which is after it
# starts the jobs system, so an example listens on nothing.
private class ServerThatStopsBeforeListening < Amber::Server
  def self.bind_tcp_listener(server : HTTP::Server, host : String, port : Int32, reuse_port : Bool, tcp_nodelay : Bool,
                             listen_backlog : Int32 = Amber::Configuration::ServerConfig::DEFAULT_LISTEN_BACKLOG) : Socket::IPAddress
    raise ListenerStepReached.new("start reached its listener step")
  end
end

describe "Amber::Server#start and the jobs system" do
  it "starts the configured workers before it listens when jobs.auto_start is true" do
    app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  auto_start: true\n  workers: 2\n  polling_interval_seconds: 0.05\n")

    with_jobs_settings(app_config) do
      expect_raises(ListenerStepReached) do
        ServerThatStopsBeforeListening.new.start
      end

      Amber::Jobs.running?.should be_true
      Amber::Jobs.number_of_running_workers.should eq(2)
    end
  end

  it "leaves the jobs system stopped when jobs.auto_start is false" do
    app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  auto_start: false\n")

    with_jobs_settings(app_config) do
      expect_raises(ListenerStepReached) do
        ServerThatStopsBeforeListening.new.start
      end

      Amber::Jobs.running?.should be_false
    end
  end
end

describe "Amber::Jobs.start" do
  it "does not add a second set of workers when the system is already running" do
    with_jobs_settings(Amber::Configuration::AppConfig.new) do
      Amber::Jobs.configuration.polling_interval = 50.milliseconds
      Amber::Jobs.start
      Amber::Jobs.start

      Amber::Jobs.number_of_running_workers.should eq(1)
    end
  end
end

private class FailureAfterWorkersStarted < Exception
end

# Raises from the work-stealing check, which `start` reads after it has
# started the regular workers.
private class ConfigurationThatFailsAfterWorkersStart < Amber::Jobs::Configuration
  def is_work_stealing_enabled? : Bool
    raise FailureAfterWorkersStarted.new("failed after the workers started")
  end
end

describe "Amber::Jobs.start with a configuration that cannot run" do
  it "raises, reports the system stopped, and lets a later valid start run workers" do
    with_jobs_settings(Amber::Configuration::AppConfig.new) do
      # `app_config=` refuses a jobs: section that cannot run, so the
      # section is broken after it is set, and read again by `start`.
      Amber.settings.jobs_v2.workers = 0
      Amber::Jobs.configuration = nil

      expect_raises(Amber::Exceptions::ConfigurationError, /jobs.workers/) do
        Amber::Jobs.start
      end

      Amber::Jobs.running?.should be_false
      Amber::Jobs.number_of_running_workers.should eq(0)

      Amber::Jobs.configuration = Amber::Jobs::Configuration.new
      Amber::Jobs.configuration.polling_interval = 50.milliseconds
      Amber::Jobs.start

      Amber::Jobs.running?.should be_true
      Amber::Jobs.number_of_running_workers.should eq(1)
    end
  end

  it "stops the workers it started when a later step raises" do
    with_jobs_settings(Amber::Configuration::AppConfig.new) do
      failing_configuration = ConfigurationThatFailsAfterWorkersStart.new
      failing_configuration.workers = 3
      failing_configuration.polling_interval = 50.milliseconds
      Amber::Jobs.configuration = failing_configuration

      expect_raises(FailureAfterWorkersStarted) do
        Amber::Jobs.start
      end

      Amber::Jobs.running?.should be_false
      Amber::Jobs.number_of_running_workers.should eq(0)

      Amber::Jobs.configuration = Amber::Jobs::Configuration.new
      Amber::Jobs.configuration.polling_interval = 50.milliseconds
      Amber::Jobs.start

      Amber::Jobs.running?.should be_true
      Amber::Jobs.number_of_running_workers.should eq(1)
    end
  end
end

describe "Amber::Jobs::Configuration.from_settings validation" do
  it "accepts one worker and the smallest positive intervals" do
    jobs_settings = jobs_settings_from_yaml("  workers: 1\n  polling_interval_seconds: 0.001\n  scheduler_interval_seconds: 0.001\n")

    Amber::Jobs::Configuration.from_settings(jobs_settings).workers.should eq(1)
  end

  it "rejects zero workers" do
    expect_raises(Amber::Exceptions::ConfigurationError, /jobs.workers/) do
      Amber::Jobs::Configuration.from_settings(jobs_settings_from_yaml("  workers: 0\n"))
    end
  end

  it "reads whole seconds written as integers" do
    configuration = Amber::Jobs::Configuration.from_settings(jobs_settings_from_yaml("  polling_interval_seconds: 2\n  scheduler_interval_seconds: 10\n"))

    configuration.polling_interval.should eq(2.seconds)
    configuration.scheduler_interval.should eq(10.seconds)
  end

  it "rejects a polling interval written as the integer 0" do
    expect_raises(Amber::Exceptions::ConfigurationError, /jobs.polling_interval_seconds/) do
      Amber::Jobs::Configuration.from_settings(jobs_settings_from_yaml("  polling_interval_seconds: 0\n"))
    end
  end

  it "rejects a scheduler interval written as the integer 0" do
    expect_raises(Amber::Exceptions::ConfigurationError, /jobs.scheduler_interval_seconds/) do
      Amber::Jobs::Configuration.from_settings(jobs_settings_from_yaml("  scheduler_interval_seconds: 0\n"))
    end
  end

  it "rejects a polling interval of zero" do
    expect_raises(Amber::Exceptions::ConfigurationError, /jobs.polling_interval_seconds/) do
      Amber::Jobs::Configuration.from_settings(jobs_settings_from_yaml("  polling_interval_seconds: 0.0\n"))
    end
  end

  it "rejects a scheduler interval of zero" do
    expect_raises(Amber::Exceptions::ConfigurationError, /jobs.scheduler_interval_seconds/) do
      Amber::Jobs::Configuration.from_settings(jobs_settings_from_yaml("  scheduler_interval_seconds: 0.0\n"))
    end
  end

  it "rejects an adapter name it cannot build, instead of using memory" do
    expect_raises(Amber::Exceptions::ConfigurationError, /jobs.adapter "redis" is unknown/) do
      Amber::Jobs::Configuration.from_settings(jobs_settings_from_yaml("  adapter: redis\n"))
    end
  end
end

describe "Amber::Jobs.stop" do
  it "marks the system stopped, so a later start starts it again" do
    with_jobs_settings(Amber::Configuration::AppConfig.new) do
      Amber::Jobs.configuration.polling_interval = 50.milliseconds
      Amber::Jobs.start
      Amber::Jobs.stop

      Amber::Jobs.running?.should be_false
      Amber::Jobs.number_of_running_workers.should eq(0)

      Amber::Jobs.start
      Amber::Jobs.running?.should be_true
      Amber::Jobs.number_of_running_workers.should eq(1)
    end
  end
end

# Records that it ran, for the one-day interval spec.
class DayIntervalTestJob < Amber::Jobs::Job
  include JSON::Serializable

  @@list_of_runs = Channel(Nil).new(1)

  def initialize
  end

  def perform
    @@list_of_runs.send(nil)
  end

  def self.list_of_runs : Channel(Nil)
    @@list_of_runs
  end
end

Amber::Jobs.register(DayIntervalTestJob)

# Keeps the messages the jobs system logs, read from the spec's fiber while
# the worker and scheduler fibers write them.
private class JobsLogMessages < Log::Backend
  @lock = Mutex.new
  @list_of_messages = [] of String

  def initialize
    super(:direct)
  end

  def write(entry : Log::Entry) : Nil
    @lock.synchronize { @list_of_messages << entry.message }
  end

  def includes?(message : String) : Bool
    @lock.synchronize { @list_of_messages.includes?(message) }
  end
end

# Waits up to five seconds for *messages* to hold *message*.
private def logged_within_five_seconds?(messages : JobsLogMessages, message : String) : Bool
  deadline = Time.instant + 5.seconds
  until messages.includes?(message)
    return false if Time.instant >= deadline
    sleep 10.milliseconds
  end
  true
end

describe "Amber::Jobs with one-day intervals, the longest accepted" do
  it "refuses a polling or scheduler interval set in code one step past one day" do
    configuration = Amber::Jobs::Configuration.new
    configuration.polling_interval = 1.day
    configuration.scheduler_interval = 1.day
    configuration.polling_interval.should eq 1.day
    configuration.scheduler_interval.should eq 1.day

    error = expect_raises(Amber::Exceptions::ConfigurationError) { configuration.polling_interval = 1.day + 1.nanosecond }
    error.message.should eq "jobs.polling_interval must be at most 86400 seconds (one day), got 86400.000000001"
    error = expect_raises(Amber::Exceptions::ConfigurationError) { configuration.scheduler_interval = 1.day + 1.nanosecond }
    error.message.should eq "jobs.scheduler_interval must be at most 86400 seconds (one day), got 86400.000000001"
    configuration.polling_interval.should eq 1.day
    configuration.scheduler_interval.should eq 1.day
  end

  it "runs a job and stops the worker and the scheduler at once" do
    app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  polling_interval_seconds: 86400\n  scheduler_interval_seconds: 86400\n")
    messages = JobsLogMessages.new
    Log.builder.bind("amber.jobs.*", :info, messages)
    begin
      with_jobs_settings(app_config) do
        Amber::Jobs.configuration.polling_interval.should eq 1.day
        DayIntervalTestJob.new.enqueue
        Amber::Jobs.start

        select
        when DayIntervalTestJob.list_of_runs.receive
        when timeout(5.seconds)
          fail "the job did not run within 5 seconds"
        end

        Amber::Jobs.stop
        logged_within_five_seconds?(messages, "Job worker stopped").should be_true
        logged_within_five_seconds?(messages, "Job scheduler stopped").should be_true
      end
    ensure
      Log.builder.unbind("amber.jobs.*", :info, messages)
    end
  end
end
