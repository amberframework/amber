require "../../spec_helper"

private def with_request_slots_env(vars : Hash(String, String), &)
  saved = vars.keys.to_h { |key| {key, ENV[key]?} }
  vars.each { |key, value| ENV[key] = value }
  begin
    yield
  ensure
    saved.each { |key, value| value ? (ENV[key] = value) : ENV.delete(key) }
  end
end

module Amber::Configuration
  describe RequestSlotsConfig do
    describe "defaults" do
      it "is off, sized at start, with 32 KiB buffers trimmed every 10 seconds and no poisoning" do
        config = RequestSlotsConfig.new
        config.enabled?.should be_false
        config.count.should be_nil
        config.buffer_bytesize.should eq 32_768
        config.trim_interval.should eq 10.seconds
        config.poison_on_release?.should be_false
      end
    end

    describe "YAML" do
      it "reads server.request_slots" do
        config = ServerConfig.from_yaml(<<-YAML).request_slots
          request_slots:
            enabled: true
            count: 64
            buffer_bytesize: 8192
            trim_interval_seconds: 0.5
            poison_on_release: true
          YAML
        config.enabled?.should be_true
        config.count.should eq 64
        config.buffer_bytesize.should eq 8_192
        config.trim_interval.should eq 0.5.seconds
        config.poison_on_release?.should be_true
      end
    end

    describe "#validate!" do
      it "names every setting out of range" do
        config = RequestSlotsConfig.new
        config.count = 0
        config.buffer_bytesize = 1_024
        config.trim_interval_seconds = 0.0
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
        error.list_of_errors.size.should eq 3
        error.message.to_s.should contain "server.request_slots.count"
        error.message.to_s.should contain "server.request_slots.buffer_bytesize"
        error.message.to_s.should contain "server.request_slots.trim_interval_seconds"
      end

      it "accepts the defaults and the largest pool" do
        config = RequestSlotsConfig.new
        config.validate!
        config.count = Amber::Server::RequestSlotPool::MAX_COUNT
        config.buffer_bytesize = RequestSlotsConfig::MAX_BUFFER_BYTESIZE
        config.validate!
      end
    end

    describe "environment overrides" do
      it "reads AMBER_SERVER_REQUEST_SLOTS_* variables" do
        with_request_slots_env({
          "AMBER_SERVER_REQUEST_SLOTS_ENABLED"               => "true",
          "AMBER_SERVER_REQUEST_SLOTS_COUNT"                 => "128",
          "AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE"       => "16384",
          "AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS" => "2.5",
          "AMBER_SERVER_REQUEST_SLOTS_POISON_ON_RELEASE"     => "true",
        }) do
          config = EnvOverride.apply_all(AppConfig.new).server.request_slots
          config.enabled?.should be_true
          config.count.should eq 128
          config.buffer_bytesize.should eq 16_384
          config.trim_interval.should eq 2.5.seconds
          config.poison_on_release?.should be_true
        end
      end
    end
  end
end
