require "../../spec_helper"

private def with_http2_env(vars : Hash(String, String), &)
  vars.each { |key, value| ENV[key] = value }
  begin
    yield
  ensure
    vars.each_key { |key| ENV.delete(key) }
  end
end

module Amber::Configuration
  describe HTTP2Config do
    describe "defaults" do
      it "serves HTTP/2 over TLS and prior-knowledge h2c with the public-server limits" do
        config = ServerConfig.new.http2
        config.enabled?.should be_true
        config.serves_h2c?.should be_true
        config.allows_extended_connect?.should be_true
        config.limits.should eq "public_server"
        config.idle_timeout.should eq 300.seconds
        config.preface_timeout.should eq 10.seconds
        config.header_timeout.should eq 10.seconds
        config.ping_timeout.should eq 20.seconds
        config.drain_timeout.should eq 30.seconds
      end

      it "takes the stream count, windows and header size from the preset" do
        limits = Amber::HTTP2::ConnectionPolicy.limits_for(HTTP2Config.new)
        limits.max_concurrent_streams.should eq 100
        limits.initial_window_size.should eq 65_535
        limits.connection_window_size.should eq 1_048_576
        limits.max_header_list_bytes.should eq 16_384
        limits.max_streams_per_connection.should eq 10_000
        limits.hpack_limits.max_table_bytes.should eq 4_096
      end
    end

    describe "#header_table_size" do
      it "sets the HPACK table the server advertises, down to 0" do
        config = HTTP2Config.new
        config.header_table_size = 0
        config.validate!
        Amber::HTTP2::ConnectionPolicy.limits_for(config).hpack_limits.max_table_bytes.should eq 0
      end

      it "refuses a size past 64 KiB" do
        config = HTTP2Config.new
        config.header_table_size = 65_537
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
        error.message.should eq "Configuration errors:\n  - server.http2.header_table_size must be between 0 and 65536, got 65537"
      end

      it "refuses a negative size" do
        config = HTTP2Config.new
        config.header_table_size = -1
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
        error.message.should eq "Configuration errors:\n  - server.http2.header_table_size must be between 0 and 65536, got -1"
      end

      it "keeps the preset's 4,096 when unset" do
        Amber::HTTP2::ConnectionPolicy.limits_for(HTTP2Config.new).hpack_limits.max_table_bytes.should eq 4_096
      end

      it "reads header_table_size from the server.http2 section" do
        yaml = <<-YAML
          http2:
            header_table_size: 0
          YAML
        config = ServerConfig.from_yaml(yaml).http2
        config.header_table_size.should eq 0
        Amber::HTTP2::ConnectionPolicy.limits_for(config).hpack_limits.max_table_bytes.should eq 0
      end
    end

    describe ".from_yaml" do
      it "reads the server.http2 section" do
        yaml = <<-YAML
          http2:
            enabled: true
            h2c: false
            extended_connect: false
            limits: internal_server
            max_concurrent_streams: 64
            idle_timeout_seconds: 60
          YAML
        config = ServerConfig.from_yaml(yaml).http2
        config.serves_h2c?.should be_false
        config.allows_extended_connect?.should be_false
        config.uses_internal_server_limits?.should be_true
        config.idle_timeout.should eq 60.seconds

        limits = Amber::HTTP2::ConnectionPolicy.limits_for(config)
        limits.max_concurrent_streams.should eq 64
        limits.allows_extended_connect?.should be_false
        Amber::HTTP2::ConnectionPolicy.limits_for(HTTP2Config.new).allows_extended_connect?.should be_true
        # Unset values come from the internal-server preset.
        limits.initial_window_size.should eq 1_048_576
        limits.max_header_list_bytes.should eq 65_536
      end
    end

    describe "#preface_timeout_seconds=" do
      it "keeps 2.5 seconds" do
        config = HTTP2Config.new
        config.preface_timeout_seconds = 2.5
        config.preface_timeout_seconds.should eq 2.5
      end

      context "at the boundary: one day" do
        it "accepts 86400 seconds" do
          config = HTTP2Config.new
          config.preface_timeout_seconds = 86_400.0
          config.validate!
          config.preface_timeout_seconds.should eq 86_400.0
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit, and keeps the value" do
          config = HTTP2Config.new
          error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.preface_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001") { config.preface_timeout_seconds = 86_400.0.next_float }
          error.message.should eq "server.http2.preface_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
          config.preface_timeout_seconds.should eq 10.0
        end
      end
    end

    describe "#idle_timeout_seconds=" do
      it "keeps 2.5 seconds" do
        config = HTTP2Config.new
        config.idle_timeout_seconds = 2.5
        config.idle_timeout_seconds.should eq 2.5
      end

      context "at the boundary: one day" do
        it "accepts 86400 seconds" do
          config = HTTP2Config.new
          config.idle_timeout_seconds = 86_400.0
          config.validate!
          config.idle_timeout_seconds.should eq 86_400.0
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit, and keeps the value" do
          config = HTTP2Config.new
          error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.idle_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001") { config.idle_timeout_seconds = 86_400.0.next_float }
          error.message.should eq "server.http2.idle_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
          config.idle_timeout_seconds.should eq 300.0
        end
      end
    end

    describe "#header_timeout_seconds=" do
      it "keeps 2.5 seconds" do
        config = HTTP2Config.new
        config.header_timeout_seconds = 2.5
        config.header_timeout_seconds.should eq 2.5
      end

      context "at the boundary: one day" do
        it "accepts 86400 seconds" do
          config = HTTP2Config.new
          config.header_timeout_seconds = 86_400.0
          config.validate!
          config.header_timeout_seconds.should eq 86_400.0
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit, and keeps the value" do
          config = HTTP2Config.new
          error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.header_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001") { config.header_timeout_seconds = 86_400.0.next_float }
          error.message.should eq "server.http2.header_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
          config.header_timeout_seconds.should eq 10.0
        end
      end
    end

    describe "#ping_timeout_seconds=" do
      it "keeps 2.5 seconds" do
        config = HTTP2Config.new
        config.ping_timeout_seconds = 2.5
        config.ping_timeout_seconds.should eq 2.5
      end

      context "at the boundary: one day" do
        it "accepts 86400 seconds" do
          config = HTTP2Config.new
          config.ping_timeout_seconds = 86_400.0
          config.validate!
          config.ping_timeout_seconds.should eq 86_400.0
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit, and keeps the value" do
          config = HTTP2Config.new
          error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.ping_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001") { config.ping_timeout_seconds = 86_400.0.next_float }
          error.message.should eq "server.http2.ping_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
          config.ping_timeout_seconds.should eq 20.0
        end
      end
    end

    describe "#drain_timeout_seconds=" do
      it "keeps 2.5 seconds" do
        config = HTTP2Config.new
        config.drain_timeout_seconds = 2.5
        config.drain_timeout_seconds.should eq 2.5
      end

      context "at the boundary: one day" do
        it "accepts 86400 seconds" do
          config = HTTP2Config.new
          config.drain_timeout_seconds = 86_400.0
          config.validate!
          config.drain_timeout_seconds.should eq 86_400.0
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit, and keeps the value" do
          config = HTTP2Config.new
          error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.drain_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001") { config.drain_timeout_seconds = 86_400.0.next_float }
          error.message.should eq "server.http2.drain_timeout_seconds must be at most 86400 seconds (one day), got 86400.00000000001"
          config.drain_timeout_seconds.should eq 30.0
        end
      end
    end

    describe "#validate!" do
      it "accepts the defaults" do
        HTTP2Config.new.validate!
      end

      it "names every bad value" do
        config = HTTP2Config.new
        config.limits = "everyone"
        config.max_concurrent_streams = 0
        config.idle_timeout_seconds = 0.0
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
        error.list_of_errors.size.should eq 3
        error.message.should eq <<-MESSAGE.chomp
          Configuration errors:
            - server.http2.limits must be one of public_server, internal_server, got "everyone"
            - server.http2.max_concurrent_streams must be between 1 and 1000000, got 0
            - server.http2.idle_timeout_seconds must be positive, got 0.0
          MESSAGE
      end

      context "at the boundary: one day" do
        it "accepts 86400 seconds for every timeout from the YAML" do
          config = HTTP2Config.from_yaml(<<-YAML)
            preface_timeout_seconds: 86400
            idle_timeout_seconds: 86400
            header_timeout_seconds: 86400
            ping_timeout_seconds: 86400
            drain_timeout_seconds: 86400
            YAML
          config.validate!
          policy = Amber::HTTP2::ConnectionPolicy.new(config)
          [policy.preface_timeout, policy.idle_timeout, policy.header_timeout, policy.ping_timeout, policy.drain_timeout].should eq [1.day] * 5
        end
      end

      context "just past the boundary: one step past one day" do
        it "raises ConfigurationError naming the setting and the limit for every timeout from the YAML" do
          ["preface_timeout_seconds", "idle_timeout_seconds", "header_timeout_seconds", "ping_timeout_seconds", "drain_timeout_seconds"].each do |setting|
            error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.#{setting} must be at most 86400 seconds (one day), got 86400.00000000001") do
              HTTP2Config.from_yaml("#{setting}: 86400.00000000001\n").validate!
            end
            error.list_of_errors.should eq ["server.http2.#{setting} must be at most 86400 seconds (one day), got 86400.00000000001"]
          end
        end

        it "raises ConfigurationError for 1e300, which crashed startup with OverflowError" do
          error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.idle_timeout_seconds must be at most 86400 seconds (one day), got 1.0e+300") { HTTP2Config.from_yaml("idle_timeout_seconds: 1e300\n").validate! }
          error.list_of_errors.should eq ["server.http2.idle_timeout_seconds must be at most 86400 seconds (one day), got 1.0e+300"]
        end
      end

      context "at the boundary: the smallest positive Float64 timeout" do
        {% for setting in %w[preface_timeout_seconds idle_timeout_seconds drain_timeout_seconds] %}
          it "accepts {{setting.id}} just above zero" do
            config = HTTP2Config.new
            config.{{setting.id}} = 0.0.next_float
            config.validate!.should be_nil
            config.{{setting.id}}.should eq 0.0.next_float
          end
        {% end %}
      end

      it "refuses 0 for every timeout with the positive message, as before the one-day limit" do
        ["preface_timeout_seconds", "idle_timeout_seconds", "header_timeout_seconds", "ping_timeout_seconds", "drain_timeout_seconds"].each do |setting|
          error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.#{setting} must be positive, got 0.0") { HTTP2Config.from_yaml("#{setting}: 0\n").validate! }
          error.list_of_errors.should eq ["server.http2.#{setting} must be positive, got 0.0"]
        end
      end
    end

    describe "environment overrides" do
      it "reads AMBER_SERVER_HTTP2_* variables" do
        with_http2_env({
          "AMBER_SERVER_HTTP2_ENABLED"                    => "false",
          "AMBER_SERVER_HTTP2_H2C"                        => "false",
          "AMBER_SERVER_HTTP2_EXTENDED_CONNECT"           => "false",
          "AMBER_SERVER_HTTP2_LIMITS"                     => "internal_server",
          "AMBER_SERVER_HTTP2_MAX_CONCURRENT_STREAMS"     => "32",
          "AMBER_SERVER_HTTP2_MAX_STREAMS_PER_CONNECTION" => "500",
          "AMBER_SERVER_HTTP2_HEADER_TABLE_SIZE"          => "0",
          "AMBER_SERVER_HTTP2_IDLE_TIMEOUT_SECONDS"       => "12.5",
          "AMBER_SERVER_HTTP2_DRAIN_TIMEOUT_SECONDS"      => "3",
        }) do
          config = EnvOverride.apply_all(AppConfig.new).server.http2
          config.enabled?.should be_false
          config.serves_h2c?.should be_false
          config.allows_extended_connect?.should be_false
          config.limits.should eq "internal_server"
          config.max_concurrent_streams.should eq 32
          config.max_streams_per_connection.should eq 500
          config.header_table_size.should eq 0
          config.idle_timeout.should eq 12.5.seconds
          config.drain_timeout.should eq 3.seconds
        end
      end
    end
  end
end

# The YAML of a default `HTTP2Config` with *setting* set to *value*.
private def http2_yaml_with(setting : String, value : UInt32) : String
  config = Amber::Configuration::HTTP2Config.new
  case setting
  when "initial_window_size"    then config.initial_window_size = value
  when "connection_window_size" then config.connection_window_size = value
  else                               config.max_header_list_bytes = value
  end
  config.to_yaml
end

# The byte count *setting* names in *config*.
private def http2_byte_count(config : Amber::Configuration::HTTP2Config, setting : String) : UInt32?
  case setting
  when "initial_window_size"    then config.initial_window_size
  when "connection_window_size" then config.connection_window_size
  else                               config.max_header_list_bytes
  end
end

module Amber::Configuration
  describe "RFC 9113 §§6.5.2 and 6.9.1 window sizes and the header list size from YAML" do
    {
      {"initial_window_size", 1_u32},
      {"connection_window_size", 65_535_u32},
      {"max_header_list_bytes", 1_u32},
    }.each do |setting, smallest|
      describe "server.http2.#{setting}" do
        it "reads 1048576 as a UInt32, and leaves it unset when the YAML says ~" do
          http2_byte_count(HTTP2Config.from_yaml("#{setting}: 1048576"), setting).should eq 1_048_576_u32
          http2_byte_count(HTTP2Config.from_yaml("#{setting}: ~"), setting).should be_nil
        end

        context "at the boundary: #{smallest} and 2147483647" do
          it "reads both, and validate! accepts them" do
            {smallest, 2_147_483_647_u32}.each do |edge|
              config = HTTP2Config.from_yaml("#{setting}: #{edge}")
              config.validate!
              http2_byte_count(config, setting).should eq edge
            end
          end
        end

        context "just past the boundary: #{smallest - 1} and 2147483648, and -1 and 9223372036854775808" do
          it "raises ConfigurationError naming the setting, the range and the number as written" do
            [(smallest.to_i64 - 1).to_s, "2147483648", "-1", "9223372036854775808"].each do |written|
              expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.#{setting} must be between #{smallest} and 2147483647, got #{written}") do
                HTTP2Config.from_yaml("#{setting}: #{written}")
              end
            end
          end
        end
      end
    end
  end

  describe HTTP2Config do
    describe ".read_written_byte_count" do
      it "reads a scalar as YAML reads integers: octal 0100000, hex 0x10000 and 1_048_576" do
        HTTP2Config.from_yaml("initial_window_size: 0100000\n").initial_window_size.should eq 32_768_u32
        HTTP2Config.from_yaml("initial_window_size: 0x10000\n").initial_window_size.should eq 65_536_u32
        HTTP2Config.from_yaml("initial_window_size: 1_048_576\n").initial_window_size.should eq 1_048_576_u32
      end

      it "reads a scalar, and an alias of a count read before" do
        config = HTTP2Config.from_yaml("initial_window_size: &window 1048576\nconnection_window_size: *window\n")
        config.initial_window_size.should eq 1_048_576_u32
        config.connection_window_size.should eq 1_048_576_u32
      end

      context "at the boundary: 2147483647" do
        it "returns it" do
          node = YAML::Nodes.parse("2147483647").nodes.first
          HTTP2Config.read_written_byte_count(node, "initial_window_size", 1_u32).should eq HTTP2Config::LARGEST_BYTE_COUNT
        end
      end

      context "just past the boundary: 2147483648, an alias of a smaller setting's count, and a list in place of a number" do
        it "raises ConfigurationError for the number and the alias, and YAML::ParseException naming the setting for the list" do
          expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.connection_window_size must be between 65535 and 2147483647, got 10") do
            HTTP2Config.from_yaml("max_header_list_bytes: &small 10\nconnection_window_size: *small\n")
          end
          node = YAML::Nodes.parse("2147483648").nodes.first
          expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.initial_window_size must be between 1 and 2147483647, got 2147483648") do
            HTTP2Config.read_written_byte_count(node, "initial_window_size", 1_u32)
          end
          list = YAML::Nodes.parse("[1]").nodes.first
          expect_raises(YAML::ParseException, /\AExpected a number of bytes for server\.http2\.initial_window_size, not YAML::Nodes::Sequence/) do
            HTTP2Config.read_written_byte_count(list, "initial_window_size", 1_u32)
          end
        end
      end
    end
  end

  describe HTTP2Config do
    describe ".check_written_byte_count!" do
      it "returns 65535, written as plain decimal text, as a UInt32" do
        HTTP2Config.check_written_byte_count!("initial_window_size", "65535", 1_u32).should eq 65_535_u32
      end

      context "at the boundary: the smallest given and 2147483647" do
        it "returns both" do
          HTTP2Config.check_written_byte_count!("connection_window_size", "65535", 65_535_u32).should eq 65_535_u32
          HTTP2Config.check_written_byte_count!("connection_window_size", "2147483647", 65_535_u32).should eq HTTP2Config::LARGEST_BYTE_COUNT
        end
      end

      context "just past the boundary: one below the smallest and 2147483648, text no Int64 holds, and text that is not plain decimal" do
        it "raises ConfigurationError naming the setting and the text as written" do
          {"65534", "2147483648", "9223372036854775808", "-9223372036854775809", "12abc", "", "0x10000", "1_048_576"}.each do |written|
            expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.connection_window_size must be between 65535 and 2147483647, got #{written}") do
              HTTP2Config.check_written_byte_count!("connection_window_size", written, 65_535_u32)
            end
          end
        end
      end
    end
  end

  describe HTTP2Config do
    describe "#initial_window_size=" do
      it "keeps 1048576 and hands it to Mica's limits" do
        config = HTTP2Config.new
        config.initial_window_size = 1_048_576
        config.validate!
        Amber::HTTP2::ConnectionPolicy.limits_for(config).initial_window_size.should eq 1_048_576
      end

      context "at the boundary: 1 and 2147483647" do
        it "validate! accepts both" do
          config = HTTP2Config.new
          config.initial_window_size = 1_u32
          config.validate!
          config.initial_window_size = HTTP2Config::LARGEST_BYTE_COUNT
          config.validate!
          config.initial_window_size.should eq HTTP2Config::LARGEST_BYTE_COUNT
        end
      end

      context "just past the boundary: 0 and 2147483648" do
        it "validate! raises ConfigurationError naming the setting and the range" do
          {0_u32, 2_147_483_648_u32}.each do |window|
            config = HTTP2Config.new
            config.initial_window_size = window
            error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.initial_window_size must be between 1 and 2147483647, got #{window}") { config.validate! }
            error.message.should eq "Configuration errors:\n  - server.http2.initial_window_size must be between 1 and 2147483647, got #{window}"
          end
        end
      end
    end
  end

  describe HTTP2Config do
    describe "#connection_window_size=" do
      it "keeps 1048576 and hands it to Mica's limits" do
        config = HTTP2Config.new
        config.connection_window_size = 1_048_576
        config.validate!
        Amber::HTTP2::ConnectionPolicy.limits_for(config).connection_window_size.should eq 1_048_576
      end

      context "at the boundary: 65535 and 2147483647" do
        it "validate! accepts both" do
          config = HTTP2Config.new
          config.connection_window_size = 65535_u32
          config.validate!
          config.connection_window_size = HTTP2Config::LARGEST_BYTE_COUNT
          config.validate!
          config.connection_window_size.should eq HTTP2Config::LARGEST_BYTE_COUNT
        end
      end

      context "just past the boundary: 65534 and 2147483648" do
        it "validate! raises ConfigurationError naming the setting and the range" do
          {65_534_u32, 2_147_483_648_u32}.each do |window|
            config = HTTP2Config.new
            config.connection_window_size = window
            error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.connection_window_size must be between 65535 and 2147483647, got #{window}") { config.validate! }
            error.message.should eq "Configuration errors:\n  - server.http2.connection_window_size must be between 65535 and 2147483647, got #{window}"
          end
        end
      end
    end
  end

  describe HTTP2Config do
    describe "#max_header_list_bytes=" do
      it "keeps 131072 and hands it to Mica's limits" do
        config = HTTP2Config.new
        config.max_header_list_bytes = 131_072
        config.validate!
        Amber::HTTP2::ConnectionPolicy.limits_for(config).max_header_list_bytes.should eq 131_072
      end

      context "at the boundary: 1 and 2147483647" do
        it "validate! accepts both, and Mica's limits take 2147483647" do
          config = HTTP2Config.new
          config.max_header_list_bytes = 1
          config.validate!
          config.max_header_list_bytes = HTTP2Config::LARGEST_BYTE_COUNT
          config.validate!
          Amber::HTTP2::ConnectionPolicy.limits_for(config).max_header_list_bytes.should eq Int32::MAX
        end
      end

      context "just past the boundary: 0 and 2147483648" do
        it "validate! raises ConfigurationError naming the setting and the range" do
          {0_u32, 2_147_483_648_u32}.each do |bytes|
            config = HTTP2Config.new
            config.max_header_list_bytes = bytes
            error = expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.max_header_list_bytes must be between 1 and 2147483647, got #{bytes}") { config.validate! }
            error.message.should eq "Configuration errors:\n  - server.http2.max_header_list_bytes must be between 1 and 2147483647, got #{bytes}"
          end
        end
      end
    end
  end

  describe HTTP2Config::InitialWindowSizeConverter do
    describe ".to_yaml" do
      it "writes initial_window_size as a number that reads back the same" do
        yaml = http2_yaml_with("initial_window_size", 1_048_576_u32)
        yaml.should contain "initial_window_size: 1048576"
        http2_byte_count(HTTP2Config.from_yaml(yaml), "initial_window_size").should eq 1_048_576_u32
      end

      context "at the boundary: 2147483647" do
        it "writes it, and it reads back" do
          yaml = http2_yaml_with("initial_window_size", HTTP2Config::LARGEST_BYTE_COUNT)
          http2_byte_count(HTTP2Config.from_yaml(yaml), "initial_window_size").should eq HTTP2Config::LARGEST_BYTE_COUNT
        end
      end

      context "just past the boundary: 2147483648, which a UInt32 holds" do
        it "writes it, and it does not read back" do
          yaml = http2_yaml_with("initial_window_size", 2_147_483_648_u32)
          expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.initial_window_size must be between 1 and 2147483647, got 2147483648") do
            HTTP2Config.from_yaml(yaml)
          end
        end
      end
    end
  end

  describe HTTP2Config::ConnectionWindowSizeConverter do
    describe ".to_yaml" do
      it "writes connection_window_size as a number that reads back the same" do
        yaml = http2_yaml_with("connection_window_size", 1_048_576_u32)
        yaml.should contain "connection_window_size: 1048576"
        http2_byte_count(HTTP2Config.from_yaml(yaml), "connection_window_size").should eq 1_048_576_u32
      end

      context "at the boundary: 2147483647" do
        it "writes it, and it reads back" do
          yaml = http2_yaml_with("connection_window_size", HTTP2Config::LARGEST_BYTE_COUNT)
          http2_byte_count(HTTP2Config.from_yaml(yaml), "connection_window_size").should eq HTTP2Config::LARGEST_BYTE_COUNT
        end
      end

      context "just past the boundary: 2147483648, which a UInt32 holds" do
        it "writes it, and it does not read back" do
          yaml = http2_yaml_with("connection_window_size", 2_147_483_648_u32)
          expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.connection_window_size must be between 65535 and 2147483647, got 2147483648") do
            HTTP2Config.from_yaml(yaml)
          end
        end
      end
    end
  end

  describe HTTP2Config::MaxHeaderListBytesConverter do
    describe ".to_yaml" do
      it "writes max_header_list_bytes as a number that reads back the same" do
        yaml = http2_yaml_with("max_header_list_bytes", 1_048_576_u32)
        yaml.should contain "max_header_list_bytes: 1048576"
        http2_byte_count(HTTP2Config.from_yaml(yaml), "max_header_list_bytes").should eq 1_048_576_u32
      end

      context "at the boundary: 2147483647" do
        it "writes it, and it reads back" do
          yaml = http2_yaml_with("max_header_list_bytes", HTTP2Config::LARGEST_BYTE_COUNT)
          http2_byte_count(HTTP2Config.from_yaml(yaml), "max_header_list_bytes").should eq HTTP2Config::LARGEST_BYTE_COUNT
        end
      end

      context "just past the boundary: 2147483648, which a UInt32 holds" do
        it "writes it, and it does not read back" do
          yaml = http2_yaml_with("max_header_list_bytes", 2_147_483_648_u32)
          expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.max_header_list_bytes must be between 1 and 2147483647, got 2147483648") do
            HTTP2Config.from_yaml(yaml)
          end
        end
      end
    end
  end

  describe Amber::HTTP2::ConnectionPolicy do
    describe ".limits_for" do
      it "hands the configured windows to Mica" do
        config = HTTP2Config.new
        config.initial_window_size = 1_048_576
        config.connection_window_size = 16_777_216
        limits = Amber::HTTP2::ConnectionPolicy.limits_for(config)
        limits.initial_window_size.should eq 1_048_576
        limits.connection_window_size.should eq 16_777_216
      end

      context "at the boundary: 2147483647 for all three" do
        it "hands Int32::MAX to Mica" do
          config = HTTP2Config.new
          config.initial_window_size = HTTP2Config::LARGEST_BYTE_COUNT
          config.connection_window_size = HTTP2Config::LARGEST_BYTE_COUNT
          config.max_header_list_bytes = HTTP2Config::LARGEST_BYTE_COUNT
          config.validate!
          limits = Amber::HTTP2::ConnectionPolicy.limits_for(config)
          {limits.initial_window_size, limits.connection_window_size, limits.max_header_list_bytes}.should eq({Int32::MAX, Int32::MAX, Int32::MAX})
        end
      end

      context "just past the boundary: 2147483648, set in code and never validated" do
        it "raises OverflowError instead of handing Mica a wrapped value" do
          config = HTTP2Config.new
          config.initial_window_size = 2_147_483_648_u32
          expect_raises(OverflowError, "Arithmetic overflow") { Amber::HTTP2::ConnectionPolicy.limits_for(config) }
        end
      end
    end
  end

  describe "AMBER_SERVER_HTTP2_* byte counts" do
    it "reads 1048576 into all three, as decimal like the other AMBER_SERVER_HTTP2_* variables" do
      with_http2_env({
        "AMBER_SERVER_HTTP2_MAX_CONCURRENT_STREAMS" => "0x10",
      }) do
        error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
        error.message.should eq %(AMBER_SERVER_HTTP2_MAX_CONCURRENT_STREAMS must be a whole number between -2147483648 and 2147483647, got "0x10")
      end
      with_http2_env({
        "AMBER_SERVER_HTTP2_INITIAL_WINDOW_SIZE"    => "1048576",
        "AMBER_SERVER_HTTP2_CONNECTION_WINDOW_SIZE" => "1048576",
        "AMBER_SERVER_HTTP2_MAX_HEADER_LIST_BYTES"  => "1048576",
      }) do
        config = EnvOverride.apply_all(AppConfig.new).server.http2
        {config.initial_window_size, config.connection_window_size, config.max_header_list_bytes}.should eq({1_048_576_u32, 1_048_576_u32, 1_048_576_u32})
      end
    end

    context "at the boundary: 2147483647" do
      it "reads it into all three" do
        with_http2_env({
          "AMBER_SERVER_HTTP2_INITIAL_WINDOW_SIZE"    => "2147483647",
          "AMBER_SERVER_HTTP2_CONNECTION_WINDOW_SIZE" => "2147483647",
          "AMBER_SERVER_HTTP2_MAX_HEADER_LIST_BYTES"  => "2147483647",
        }) do
          config = EnvOverride.apply_all(AppConfig.new).server.http2
          {config.initial_window_size, config.connection_window_size, config.max_header_list_bytes}.should eq({2_147_483_647_u32, 2_147_483_647_u32, 2_147_483_647_u32})
        end
      end
    end

    context "just past the boundary: 2147483648, -1 and 9223372036854775808, and 0x10, which the other AMBER_SERVER_HTTP2_* variables refuse too" do
      it "raises ConfigurationError naming the setting and the number as written" do
        {
          {"INITIAL_WINDOW_SIZE", "initial_window_size", 1},
          {"CONNECTION_WINDOW_SIZE", "connection_window_size", 65_535},
          {"MAX_HEADER_LIST_BYTES", "max_header_list_bytes", 1},
        }.each do |variable, setting, smallest|
          {"2147483648", "-1", "9223372036854775808", "0x10"}.each do |written|
            with_http2_env({"AMBER_SERVER_HTTP2_#{variable}" => written}) do
              expect_raises(Amber::Exceptions::ConfigurationError, "server.http2.#{setting} must be between #{smallest} and 2147483647, got #{written}") do
                EnvOverride.apply_all(AppConfig.new)
              end
            end
          end
        end
      end
    end
  end
end

# Runs the block with a settings file of its own for the `test` environment,
# and loads the suite's settings again afterward. The block writes the file.
private def with_test_settings_file(&) : Nil
  earlier_path = Amber.path
  directory = File.tempname("amber-http2-settings")
  settings_file = File.join(directory, "test.yml")
  Dir.mkdir_p(directory)
  begin
    Amber.path = directory
    yield settings_file
  ensure
    Amber.path = earlier_path
    Amber.env = :test
    File.delete?(settings_file)
    Dir.delete?(directory)
  end
end

module Amber::Configuration
  describe HTTP2Config do
    describe "#max_streams_per_connection" do
      it "takes 10,000 streams from the public preset and 1,000,000 from the internal one when unset" do
        { {HTTP2Config::LIMITS_PUBLIC_SERVER, 10_000}, {HTTP2Config::LIMITS_INTERNAL_SERVER, 1_000_000} }.each do |preset, stream_count|
          config = HTTP2Config.from_yaml("limits: #{preset}")
          config.max_streams_per_connection.should be_nil
          config.validate!
          Amber::HTTP2::ConnectionPolicy.new(config).limits.max_streams_per_connection.should eq stream_count
        end
      end

      context "at the boundary: 1 and 2147483647" do
        it "validate! accepts both, and Mica's limits take them" do
          {1, Int32::MAX}.each do |stream_count|
            config = HTTP2Config.from_yaml("max_streams_per_connection: #{stream_count}")
            config.validate!
            Amber::HTTP2::ConnectionPolicy.new(config).limits.max_streams_per_connection.should eq stream_count
          end
        end
      end

      context "just past the boundary: 0 and 2147483648" do
        it "validate! raises ConfigurationError for 0, naming the setting" do
          config = HTTP2Config.from_yaml("max_streams_per_connection: 0")
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n  - server.http2.max_streams_per_connection must be positive, got 0"
        end

        it "raises YAML::ParseException for 2147483648 and keeps the settings already in place" do
          with_test_settings_file do |settings_file|
            File.write(settings_file, "server:\n  http2:\n    max_streams_per_connection: 3\n")
            Amber.env = :test

            File.write(settings_file, "server:\n  http2:\n    max_streams_per_connection: 2147483648\n")
            error = expect_raises(YAML::ParseException) { Amber.env = :test }
            error.message.should eq "Couldn't parse (Int32 | Nil) at line 3, column 33"

            Amber::HTTP2::ConnectionPolicy.new(Amber.settings.server.http2).limits.max_streams_per_connection.should eq 3
          end
        end
      end
    end
  end
end
