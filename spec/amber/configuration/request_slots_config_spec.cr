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
          {1_u16, Amber::Server::RequestSlotPool::MAX_COUNT}.each do |count|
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

      context "at the boundary: trim_interval_seconds above zero" do
        it "accepts the smallest positive Float64 setting" do
          config = RequestSlotsConfig.new
          config.trim_interval_seconds = 0.0.next_float
          config.validate!.should be_nil
          config.trim_interval_seconds.should eq 0.0.next_float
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

      context "just past the boundary: trim_interval_seconds zero, above 86,400, infinite or not a number" do
        it "raises ConfigurationError naming the setting instead of failing at boot" do
          {0.0, 86_400.0.next_float, 86_400.5, Float64::INFINITY, Float64::NAN, 1e300}.each do |seconds|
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

      describe "AMBER_SERVER_REQUEST_SLOTS_COUNT" do
        {"1" => 1_u16, "16384" => 16_384_u16}.each do |value, count|
          context "at the boundary: #{value}" do
            it "sets server.request_slots.count" do
              with_request_slots_env({"AMBER_SERVER_REQUEST_SLOTS_COUNT" => value}) do
                EnvOverride.apply_all(AppConfig.new).server.request_slots.count.should eq count
              end
            end
          end
        end

        {"0", "-1", "16385"}.each do |value|
          context "just past the boundary: #{value}" do
            it "raises with the whole message" do
              with_request_slots_env({"AMBER_SERVER_REQUEST_SLOTS_COUNT" => value}) do
                error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                error.message.should eq "server.request_slots.count must be between 1 and 16384, got #{value}"
              end
            end
          end
        end
      end

      describe "AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE" do
        {"4096" => 4_096_u32, "1048576" => 1_048_576_u32}.each do |value, buffer_bytesize|
          context "at the boundary: #{value}" do
            it "sets server.request_slots.buffer_bytesize" do
              with_request_slots_env({"AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE" => value}) do
                EnvOverride.apply_all(AppConfig.new).server.request_slots.buffer_bytesize.should eq buffer_bytesize
              end
            end
          end
        end

        {"4095", "-1", "1048577"}.each do |value|
          context "just past the boundary: #{value}" do
            it "raises with the whole message" do
              with_request_slots_env({"AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE" => value}) do
                error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                error.message.should eq "server.request_slots.buffer_bytesize must be between 4096 and 1048576, got #{value}"
              end
            end
          end
        end

        context "missing" do
          it "keeps the default, 32768" do
            with_request_slots_env({} of String => String) do
              EnvOverride.apply_all(AppConfig.new).server.request_slots.buffer_bytesize.should eq 32_768_u32
            end
          end
        end
      end
    end

    describe "count" do
      it "is a UInt16 when set" do
        ServerConfig.from_yaml("request_slots:\n  count: 64").request_slots.count.should be_a UInt16
      end

      context "missing from YAML" do
        it "is nil, sized when the server starts" do
          ServerConfig.from_yaml("request_slots:\n  enabled: true").request_slots.count.should be_nil
        end
      end

      {1_u16, 16_384_u16}.each do |count|
        context "at the boundary: #{count} in YAML" do
          it "reads it and validates" do
            config = ServerConfig.from_yaml("request_slots:\n  count: #{count}").request_slots
            config.validate!
            config.count.should eq count
          end
        end
      end

      {"0", "-1", "16385"}.each do |count|
        context "just past the boundary: #{count} in YAML" do
          it "raises with the whole message" do
            error = expect_raises(Amber::Exceptions::ConfigurationError) do
              ServerConfig.from_yaml("request_slots:\n  count: #{count}")
            end
            error.message.should eq "server.request_slots.count must be between 1 and 16384, got #{count}"
          end
        end
      end
    end

    describe ".count_within_range" do
      it "returns 4,096 as a UInt16" do
        RequestSlotsConfig.count_within_range(4_096_i64).should eq 4_096_u16
      end

      context "at the boundary: 1 and 16384" do
        it "returns each" do
          RequestSlotsConfig.count_within_range(1_i64).should eq 1_u16
          RequestSlotsConfig.count_within_range(16_384_i64).should eq 16_384_u16
        end
      end

      context "just past the boundary: 0" do
        it "raises with the whole message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { RequestSlotsConfig.count_within_range(0_i64) }
          error.message.should eq "server.request_slots.count must be between 1 and 16384, got 0"
        end
      end

      context "just past the boundary: 16385" do
        it "raises with the whole message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { RequestSlotsConfig.count_within_range(16_385_i64) }
          error.message.should eq "server.request_slots.count must be between 1 and 16384, got 16385"
        end
      end
    end

    describe RequestSlotsConfig::CountConverter do
      describe ".to_yaml" do
        it "writes the count as a plain YAML integer" do
          config = ServerConfig.new
          config.request_slots.count = 64_u16
          config.to_yaml.should contain "count: 64\n"
        end

        context "at the boundary: 1 and 16384" do
          it "reads back what it wrote" do
            {1_u16, 16_384_u16}.each do |count|
              config = ServerConfig.new
              config.request_slots.count = count
              ServerConfig.from_yaml(config.to_yaml).request_slots.count.should eq count
            end
          end
        end

        context "just past the boundary: 16385 set in code" do
          it "writes it, and reading it back raises with the whole message" do
            config = ServerConfig.new
            config.request_slots.count = 16_385_u16
            yaml = config.to_yaml
            yaml.should contain "count: 16385"
            error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.from_yaml(yaml) }
            error.message.should eq "server.request_slots.count must be between 1 and 16384, got 16385"
          end
        end
      end
    end

    describe "buffer_bytesize" do
      it "is a UInt32" do
        ServerConfig.from_yaml("request_slots:\n  buffer_bytesize: 8192").request_slots.buffer_bytesize.should be_a UInt32
      end

      context "missing from YAML" do
        it "is 32768" do
          ServerConfig.from_yaml("request_slots:\n  enabled: true").request_slots.buffer_bytesize.should eq 32_768_u32
        end
      end

      {4_096_u32, 1_048_576_u32}.each do |buffer_bytesize|
        context "at the boundary: #{buffer_bytesize} in YAML" do
          it "reads it and validates" do
            config = ServerConfig.from_yaml("request_slots:\n  buffer_bytesize: #{buffer_bytesize}").request_slots
            config.validate!
            config.buffer_bytesize.should eq buffer_bytesize
          end
        end
      end

      {"4095", "-1", "1048577"}.each do |buffer_bytesize|
        context "just past the boundary: #{buffer_bytesize} in YAML" do
          it "raises with the whole message" do
            error = expect_raises(Amber::Exceptions::ConfigurationError) do
              ServerConfig.from_yaml("request_slots:\n  buffer_bytesize: #{buffer_bytesize}")
            end
            error.message.should eq "server.request_slots.buffer_bytesize must be between 4096 and 1048576, got #{buffer_bytesize}"
          end
        end
      end
    end

    describe ".buffer_bytesize_within_range" do
      it "returns 32,768 as a UInt32" do
        RequestSlotsConfig.buffer_bytesize_within_range(32_768_i64).should eq 32_768_u32
      end

      context "at the boundary: 4096 and 1048576" do
        it "returns each" do
          RequestSlotsConfig.buffer_bytesize_within_range(4_096_i64).should eq 4_096_u32
          RequestSlotsConfig.buffer_bytesize_within_range(1_048_576_i64).should eq 1_048_576_u32
        end
      end

      context "just past the boundary: 4095" do
        it "raises with the whole message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { RequestSlotsConfig.buffer_bytesize_within_range(4_095_i64) }
          error.message.should eq "server.request_slots.buffer_bytesize must be between 4096 and 1048576, got 4095"
        end
      end

      context "just past the boundary: 1048577" do
        it "raises with the whole message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { RequestSlotsConfig.buffer_bytesize_within_range(1_048_577_i64) }
          error.message.should eq "server.request_slots.buffer_bytesize must be between 4096 and 1048576, got 1048577"
        end
      end
    end

    describe RequestSlotsConfig::BufferBytesizeConverter do
      describe ".to_yaml" do
        it "writes the size as a plain YAML integer" do
          config = ServerConfig.new
          config.request_slots.buffer_bytesize = 8_192_u32
          config.to_yaml.should contain "buffer_bytesize: 8192\n"
        end

        context "at the boundary: 4096 and 1048576" do
          it "reads back what it wrote" do
            {4_096_u32, 1_048_576_u32}.each do |buffer_bytesize|
              config = ServerConfig.new
              config.request_slots.buffer_bytesize = buffer_bytesize
              ServerConfig.from_yaml(config.to_yaml).request_slots.buffer_bytesize.should eq buffer_bytesize
            end
          end
        end

        context "just past the boundary: 1048577 set in code" do
          it "writes it, and reading it back raises with the whole message" do
            config = ServerConfig.new
            config.request_slots.buffer_bytesize = 1_048_577_u32
            yaml = config.to_yaml
            yaml.should contain "buffer_bytesize: 1048577"
            error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.from_yaml(yaml) }
            error.message.should eq "server.request_slots.buffer_bytesize must be between 4096 and 1048576, got 1048577"
          end
        end
      end
    end
  end
end
