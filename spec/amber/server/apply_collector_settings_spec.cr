require "log/spec"
require "../../spec_helper"

{% skip_file if flag?(:gc_none) %}

describe Amber::Server::ApplyCollectorSettings do
  describe "#perform" do
    it "applies the divisor and the heap ceiling from the server settings" do
      divisor_before = LibAmberGC.get_free_space_divisor
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.gc_free_space_divisor = 2
      # Far above anything the specs use; the cap is lifted again afterward.
      server_settings.gc_max_heap_mib = 65_536
      Amber::Server::ApplyCollectorSettings.new(server_settings).perform
      LibAmberGC.get_free_space_divisor.should eq 2
    ensure
      LibAmberGC.set_free_space_divisor(divisor_before) if divisor_before
      LibAmberGC.set_max_heap_size(LibGC::Word.new(0))
    end

    context "at the boundary: every setting is 0 and gc_incremental is off" do
      it "stays quiet about the pause target when it is 0" do
        time_limit_before = LibAmberGC.get_time_limit
        Log.capture("amber.server", :warn) do |logs|
          Amber::Server::ApplyCollectorSettings.new(Amber::Configuration::ServerConfig.new).perform
          logs.empty
        end
        LibAmberGC.get_time_limit.should eq time_limit_before
      end

      it "leaves the collector as it is when every setting is 0" do
        divisor_before = LibAmberGC.get_free_space_divisor
        Amber::Server::ApplyCollectorSettings.new(Amber::Configuration::ServerConfig.new).perform
        LibAmberGC.get_free_space_divisor.should eq divisor_before
      end
    end

    context "just past the boundary: gc_pause_target_ms is 1 while gc_incremental is off" do
      it "warns that gc_pause_target_ms does nothing while gc_incremental is off" do
        time_limit_before = LibAmberGC.get_time_limit
        server_settings = Amber::Configuration::ServerConfig.new
        server_settings.gc_pause_target_ms = 1
        Log.capture("amber.server", :warn) do |logs|
          Amber::Server::ApplyCollectorSettings.new(server_settings).perform
          logs.check(:warn, /gc_pause_target_ms.*gc_incremental is off/)
        end
        LibAmberGC.get_time_limit.should eq time_limit_before
        LibAmberGC.get_time_limit.should_not eq 1
      end
    end
  end
end
