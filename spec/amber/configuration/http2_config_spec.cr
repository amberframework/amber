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
