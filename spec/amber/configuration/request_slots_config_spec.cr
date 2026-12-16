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
        error.message.should eq <<-MESSAGE.chomp
          Configuration errors:
            - server.request_slots.count must be between 1 and 16384, got 0
            - server.request_slots.buffer_bytesize must be between 4096 and 1048576, got 1024
            - server.request_slots.trim_interval_seconds must be a number above 0 and at most 86400 (one day), got 0.0
          MESSAGE
      end

      it "accepts the defaults" do
        RequestSlotsConfig.new.validate!.should be_nil
      end

      context "at the boundary: count 1 and 16,384, buffer_bytesize 4,096 and 1,048,576" do
        it "accepts each edge" do
          {1, Amber::Server::RequestSlotPool::MAX_COUNT}.each do |count|
            {RequestSlotsConfig::MIN_BUFFER_BYTESIZE, RequestSlotsConfig::MAX_BUFFER_BYTESIZE}.each do |buffer_bytesize|
              config = RequestSlotsConfig.new
              config.count = count
              config.buffer_bytesize = buffer_bytesize
              config.validate!.should be_nil
            end
          end
        end
      end

      context "just past the boundary: count 16,385, buffer_bytesize 4,095 and 1,048,577" do
        it "raises ConfigurationError naming the setting" do
          config = RequestSlotsConfig.new
          config.count = Amber::Server::RequestSlotPool::MAX_COUNT + 1
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n  - server.request_slots.count must be between 1 and 16384, got 16385"

          {RequestSlotsConfig::MIN_BUFFER_BYTESIZE - 1, RequestSlotsConfig::MAX_BUFFER_BYTESIZE + 1}.each do |buffer_bytesize|
            config = RequestSlotsConfig.new
            config.buffer_bytesize = buffer_bytesize
            error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
            error.message.should eq "Configuration errors:\n  - server.request_slots.buffer_bytesize must be between 4096 and 1048576, got #{buffer_bytesize}"
          end
        end
      end

      context "at the boundary: trim_interval_seconds 86,400 (one day)" do
        it "accepts it" do
          config = RequestSlotsConfig.new
          config.trim_interval_seconds = RequestSlotsConfig::MAX_TRIM_INTERVAL_SECONDS
          config.validate!.should be_nil
          config.trim_interval.should eq 1.day
        end
      end

      context "just past the boundary: trim_interval_seconds above 86,400, infinite or not a number" do
        it "raises ConfigurationError naming the setting instead of failing at boot" do
          {86_400.5, Float64::INFINITY, Float64::NAN, 1e300}.each do |seconds|
            config = RequestSlotsConfig.new
            config.trim_interval_seconds = seconds
            error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
            error.message.should eq "Configuration errors:\n  - server.request_slots.trim_interval_seconds must be a number above 0 and at most 86400 (one day), got #{seconds}"
          end
        end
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
