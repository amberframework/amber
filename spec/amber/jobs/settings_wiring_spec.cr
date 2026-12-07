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
    app_config = Amber::Configuration::AppConfig.from_yaml("jobs:\n  workers: 0\n")

    with_jobs_settings(app_config) do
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
