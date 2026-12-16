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
        error.message.to_s.should contain "server.http2.header_table_size"
      end

      it "refuses a negative size" do
        config = HTTP2Config.new
        config.header_table_size = -1
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
        error.message.to_s.should contain "server.http2.header_table_size"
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
        error.message.to_s.should contain "server.http2.limits"
        error.message.to_s.should contain "server.http2.max_concurrent_streams"
        error.message.to_s.should contain "server.http2.idle_timeout_seconds"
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

module Amber::Configuration
  describe "RFC 9113 §§6.5.2 and 6.9.1 window sizes from YAML" do
    {"initial_window_size", "connection_window_size"}.each do |setting|
      it "refuses #{setting} at one past the 31-bit window" do
        error = expect_raises(YAML::ParseException) do
          HTTP2Config.from_yaml("#{setting}: 2147483648")
        end
        error.message.should eq "Couldn't parse (Int32 | Nil) at line 1, column #{setting.bytesize + 3}"
      end
    end
  end
end
