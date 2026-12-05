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

    it "warns that gc_pause_target_ms does nothing while gc_incremental is off" do
      server_settings = Amber::Configuration::ServerConfig.new
      server_settings.gc_pause_target_ms = 5
      Log.capture("amber.server", :warn) do |logs|
        Amber::Server::ApplyCollectorSettings.new(server_settings).perform
        logs.check(:warn, /gc_pause_target_ms.*gc_incremental is off/)
      end
    end

    it "stays quiet about the pause target when it is 0" do
      Log.capture("amber.server", :warn) do |logs|
        Amber::Server::ApplyCollectorSettings.new(Amber::Configuration::ServerConfig.new).perform
        logs.empty
      end
    end

    it "leaves the collector as it is when every setting is 0" do
      divisor_before = LibAmberGC.get_free_space_divisor
      Amber::Server::ApplyCollectorSettings.new(Amber::Configuration::ServerConfig.new).perform
      LibAmberGC.get_free_space_divisor.should eq divisor_before
    end
  end
end
