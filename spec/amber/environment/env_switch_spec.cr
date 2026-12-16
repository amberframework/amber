require "file_utils"
require "log/spec"
require "../../spec_helper"

# Points Amber at an empty settings directory for the block, then restores
# the suite's path and the test environment.
private def with_empty_settings_directory(& : String ->) : Nil
  earlier_path = Amber.path
  directory = File.tempname("amber-env-switch")
  Dir.mkdir_p(directory)
  begin
    Amber.path = directory
    yield File.expand_path(directory)
  ensure
    Amber.path = earlier_path
    Amber.env = :test
    FileUtils.rm_rf(directory)
  end
end

describe "Amber.env= with a missing environment file (#2128)" do
  %w(production staging testing).each do |environment|
    it "refuses #{environment}, leaving the environment and settings as they were" do
      with_empty_settings_directory do |directory|
        earlier_settings = Amber.settings
        # Other specs build `Env.new` with their own names, which writes
        # AMBER_ENV, so the check is that a refused switch leaves it alone.
        earlier_variable = ENV["AMBER_ENV"]?
        expect_raises(Amber::Exceptions::EnvironmentFileMissing,
          "Environment file missing for #{environment}: Amber looked for #{directory}/#{environment}.yml " \
          "and #{directory}/.#{environment}.enc. Outside development and test Amber does not start on default settings; " \
          "add one of these files, or set AMBER_ROOT to the application's root directory.") do
          Amber.env = environment
        end
        Amber.env.to_s.should eq("test")
        ENV["AMBER_ENV"]?.should eq(earlier_variable)
        Amber.settings.same?(earlier_settings).should be_true
      end
    end
  end

  {:development => "development", :test => "test", :Development => "development"}.each do |argument, environment|
    it "switches to #{argument.inspect} on the defaults with one warning naming both paths" do
      with_empty_settings_directory do |directory|
        ::Log.capture("amber.environment", :warn) do |logs|
          Amber.env = argument
          logs.next(:warn, "Environment file missing for #{environment} at #{directory}/#{environment}.yml " \
                           "or #{directory}/.#{environment}.enc. Using default settings.")
          logs.empty
        end
        Amber.env.to_s.should eq(environment)
        Amber.settings.port.should eq(3000)
      end
    end
  end
end
