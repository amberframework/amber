require "../../spec_helper"

{% skip_file if flag?(:gc_none) %}

{% if flag?(:darwin) %}
  describe Amber::Server::EnableIncrementalCollection do
    it "leaves the collector as it is on macOS" do
      Amber::Server::EnableIncrementalCollection.new(5).perform.should be_false
    end
  end
{% else %}
  # Incremental mode cannot be turned off again, so the spec turns it on in a
  # second run of this spec binary, which reports and exits before any spec
  # runs (`LibC._exit` skips the spec runner's at_exit).
  if pause_target = ENV["AMBER_SPEC_ENABLE_INCREMENTAL_COLLECTION"]?
    ::Log.warn { "collector probe warning" }
    is_incremental = Amber::Server::EnableIncrementalCollection.new(pause_target.to_i).perform
    list_of_strings = Array.new(20_000) { |index| "string #{index}" }
    GC.collect
    STDOUT.puts "incremental=#{is_incremental} time_limit=#{LibAmberGC.get_time_limit} strings=#{list_of_strings.size}"
    STDOUT.flush
    LibC._exit(0)
  end

  # This spec binary, run again to turn incremental mode on in a fresh process.
  private def spec_binary_path : String
    Process.executable_path || raise "this platform does not report the spec binary's path"
  end

  describe Amber::Server::EnableIncrementalCollection do
    describe "#perform" do
      it "turns on incremental collection with the pause target, and the program keeps working" do
        output = IO::Memory.new
        logs = IO::Memory.new
        status = Process.run(spec_binary_path, env: {"AMBER_SPEC_ENABLE_INCREMENTAL_COLLECTION" => "5"}, output: output, error: logs)
        status.success?.should be_true
        output.to_s.should eq "incremental=true time_limit=5 strings=20000\n"
        logs.to_s.should contain "collector probe warning"
      end

      it "keeps the collector's own pause target when the setting is 0" do
        output = IO::Memory.new
        logs = IO::Memory.new
        status = Process.run(spec_binary_path, env: {"AMBER_SPEC_ENABLE_INCREMENTAL_COLLECTION" => "0"}, output: output, error: logs)
        status.success?.should be_true
        output.to_s.should eq "incremental=true time_limit=#{LibAmberGC.get_time_limit} strings=20000\n"
        logs.to_s.should contain "collector probe warning"
      end
    end
  end
{% end %}
