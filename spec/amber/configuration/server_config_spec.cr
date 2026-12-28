require "../../spec_helper"

module Amber::Configuration
  describe ServerConfig do
    describe "defaults" do
      it "has sensible default values" do
        config = ServerConfig.new
        config.host.should eq "localhost"
        config.port.should eq 3000
        config.port_reuse.should be_true
        config.process_count.should eq 1
        config.secret_key_base.should eq ""
        config.gc_initial_heap_mib.should eq 0
        config.tcp_nodelay?.should be_true
      end

      it "has a 4,096 backlog, no connection limit, and a 150 s keep-alive idle timeout as its only deadline" do
        config = ServerConfig.new
        config.listen_backlog.should eq 4_096
        config.max_connections.should eq 0
        config.keep_alive_timeout_seconds.should eq 150
        ServerConfig::DEFAULT_KEEP_ALIVE_TIMEOUT_SECONDS.should eq 150
        config.keep_alive_timeout_under_pressure_seconds.should eq 0
        config.request_head_timeout_seconds.should eq 0
        config.request_body_timeout_seconds.should eq 0
        config.write_timeout_seconds.should eq 0
        config.gc_free_space_divisor.should eq 0
      end

      it "leaves the collector's heap uncapped and its collections whole" do
        config = ServerConfig.new
        config.gc_max_heap_mib.should eq 0
        config.gc_incremental?.should be_false
        config.gc_pause_target_ms.should eq 0
      end

      it "trusts only loopback proxies" do
        ServerConfig.new.trusted_proxies.should eq ["127.0.0.0/8", "::1"]
      end
    end

    describe "#trusted_proxies" do
      it "deserializes a list of addresses and CIDR blocks" do
        yaml = <<-YAML
        trusted_proxies:
          - "127.0.0.1"
          - "10.0.0.0/8"
        YAML

        ServerConfig.from_yaml(yaml).trusted_proxies.should eq ["127.0.0.1", "10.0.0.0/8"]
      end

      it "reparses the networks when a new list is assigned" do
        config = ServerConfig.new
        peer = Socket::IPAddress.new("10.0.0.5", 0)
        config.trusted_proxy_networks.any?(&.includes?(peer)).should be_false

        config.trusted_proxies = ["127.0.0.0/8", "10.0.0.0/8"]
        config.trusted_proxy_networks.any?(&.includes?(peer)).should be_true
        config.trusted_proxies.should eq ["127.0.0.0/8", "10.0.0.0/8"]
      end

      it "hands out the parsed networks read-only" do
        config = ServerConfig.new
        expect_raises(Exception, /read-only/i) do
          config.trusted_proxy_networks[0] = Amber::Support::TrustedProxyNetwork.parse("0.0.0.0/1")
        end
        config.trusted_proxy_networks.first.notation.should eq "127.0.0.0/8"
      end

      it "returns a copy, so editing it cannot change the trusted list" do
        config = ServerConfig.new
        list_of_notations = config.trusted_proxies
        list_of_notations << "10.0.0.0/8"

        config.trusted_proxies.should eq ["127.0.0.0/8", "::1"]
        config.trusted_proxy_networks.size.should eq 2
      end

      it "keeps the list it was given when the caller edits that array later" do
        config = ServerConfig.new
        list_of_notations = ["10.0.0.0/8"]
        config.trusted_proxies = list_of_notations
        list_of_notations << "192.0.2.0/24"

        config.trusted_proxies.should eq ["10.0.0.0/8"]
      end

      it "rejects a block that trusts every address" do
        ["0.0.0.0/0", "::/0"].each do |notation|
          config = ServerConfig.new
          expect_raises(Amber::Exceptions::ConfigurationError, /trusts every address/) do
            config.trusted_proxies = ["127.0.0.1", notation]
          end
          config.trusted_proxies.should eq ["127.0.0.0/8", "::1"]
        end
      end

      it "rejects a bad entry while YAML loads" do
        expect_raises(Amber::Exceptions::ConfigurationError, /"proxy.internal"/) do
          ServerConfig.from_yaml(%(trusted_proxies: ["proxy.internal"]))
        end
        expect_raises(Amber::Exceptions::ConfigurationError, /trusts every address/) do
          ServerConfig.from_yaml(%(trusted_proxies: ["0.0.0.0/0"]))
        end
      end

      it "rejects server.unix_socket together with server.ssl" do
        config = ServerConfig.new
        config.unix_socket = "/run/app.sock"
        config.ssl.key_file = __FILE__
        config.ssl.cert_file = __FILE__

        expect_raises(Amber::Exceptions::ConfigurationError, /unix_socket/) do
          config.validate!
        end
      end

      it "rejects server.unix_socket with more than one process" do
        config = ServerConfig.new
        config.unix_socket = "/run/app.sock"
        config.process_count = 2

        expect_raises(Amber::Exceptions::ConfigurationError, /unix_socket/) do
          config.validate!
        end
      end

      it "listens on a UNIX socket only when a path is set" do
        config = ServerConfig.new
        config.listens_on_unix_socket?.should be_false
        config.unix_socket = ""
        config.listens_on_unix_socket?.should be_false
        config.unix_socket = "/run/app.sock"
        config.listens_on_unix_socket?.should be_true
      end

      it "rejects an entry that is not an address when it is assigned" do
        config = ServerConfig.new

        expect_raises(Amber::Exceptions::ConfigurationError, /trusted_proxies/) do
          config.trusted_proxies = ["proxy.internal"]
        end
      end
    end

    describe "#trusted_proxy_headers" do
      it "reads X-Forwarded-* headers by default" do
        config = ServerConfig.new
        config.trusted_proxy_headers.should eq "x-forwarded"
        config.reads_forwarded_header?.should be_false
      end

      it "reads the Forwarded header when set to forwarded" do
        config = ServerConfig.from_yaml(%(trusted_proxy_headers: "forwarded"))
        config.trusted_proxy_headers.should eq "forwarded"
        config.reads_forwarded_header?.should be_true
      end

      it "rejects any other value while YAML loads and when assigned" do
        expect_raises(Amber::Exceptions::ConfigurationError, /trusted_proxy_headers/) do
          ServerConfig.from_yaml(%(trusted_proxy_headers: "both"))
        end

        config = ServerConfig.new
        expect_raises(Amber::Exceptions::ConfigurationError, /trusted_proxy_headers/) do
          config.trusted_proxy_headers = "x-real-ip"
        end
        config.trusted_proxy_headers.should eq "x-forwarded"
      end
    end

    describe "YAML deserialization" do
      it "deserializes from YAML" do
        yaml = <<-YAML
        host: "0.0.0.0"
        port: 4000
        port_reuse: false
        process_count: 4
        secret_key_base: "a-very-long-secret-key-that-is-at-least-32-chars"
        ssl:
          key_file: ~
          cert_file: ~
        YAML

        config = ServerConfig.from_yaml(yaml)
        config.host.should eq "0.0.0.0"
        config.port.should eq 4000
        config.port_reuse.should be_false
        config.process_count.should eq 4
        config.secret_key_base.should eq "a-very-long-secret-key-that-is-at-least-32-chars"
      end

      it "reads tcp_nodelay" do
        ServerConfig.from_yaml("tcp_nodelay: false").tcp_nodelay?.should be_false
        ServerConfig.from_yaml("port: 3000").tcp_nodelay?.should be_true
      end

      it "reads the starting heap size in MiB" do
        ServerConfig.from_yaml("gc_initial_heap_mib: 32").gc_initial_heap_mib.should eq 32
      end

      it "deserializes with SSL config" do
        yaml = <<-YAML
        host: "localhost"
        port: 443
        ssl:
          key_file: "/path/to/key.pem"
          cert_file: "/path/to/cert.pem"
        YAML

        config = ServerConfig.from_yaml(yaml)
        config.ssl.key_file.should eq "/path/to/key.pem"
        config.ssl.cert_file.should eq "/path/to/cert.pem"
        config.ssl.is_enabled?.should be_true
      end
    end

    describe "#validate!" do
      it "reads listen_backlog, max_connections and gc_free_space_divisor from YAML" do
        config = ServerConfig.from_yaml(<<-YAML)
        listen_backlog: 1024
        max_connections: 500
        gc_free_space_divisor: 1
        YAML

        config.listen_backlog.should eq 1_024
        config.max_connections.should eq 500
        config.gc_free_space_divisor.should eq 1
      end

      it "accepts max_connections 0, which removes the limit" do
        config = ServerConfig.new
        config.max_connections = 0
        config.validate!
      end

      describe "server.max_connections" do
        it "is a UInt32 whose largest value is Int32::MAX" do
          ServerConfig.new.max_connections.should be_a UInt32
          ServerConfig::LARGEST_MAX_CONNECTIONS.should eq 2_147_483_647_u32
        end

        {0_u32, 1_u32, 2_147_483_647_u32}.each do |max_connections|
          context "at the boundary: #{max_connections}" do
            it "reads it from YAML and validates" do
              config = ServerConfig.from_yaml("max_connections: #{max_connections}")
              config.validate!
              config.max_connections.should eq max_connections
            end

            it "validates it set in code" do
              config = ServerConfig.new
              config.max_connections = max_connections
              config.validate!
              config.max_connections.should eq max_connections
            end
          end
        end

        {"-1", "2147483648"}.each do |max_connections|
          context "just past the boundary: #{max_connections} in YAML" do
            it "raises with the whole message" do
              error = expect_raises(Amber::Exceptions::ConfigurationError) do
                ServerConfig.from_yaml("max_connections: #{max_connections}")
              end
              error.message.should eq "server.max_connections must be between 0 (no limit) and 2147483647, got #{max_connections}"
            end
          end
        end

        context "just past the boundary: 2147483648 set in code" do
          it "raises with the whole message" do
            config = ServerConfig.new
            config.max_connections = 2_147_483_648_u32
            error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
            error.message.should eq "server.max_connections must be between 0 (no limit) and 2147483647, got 2147483648"
          end
        end

        context "missing from YAML" do
          it "is 0, no limit" do
            ServerConfig.from_yaml("listen_backlog: 1024").max_connections.should eq 0_u32
          end
        end

        it "writes the value back as YAML" do
          config = ServerConfig.from_yaml("max_connections: 3000")
          ServerConfig.from_yaml(config.to_yaml).max_connections.should eq 3_000_u32
        end
      end

      describe "server.port" do
        it "is 3000 by default and writes back as YAML" do
          ServerConfig.new.port.should eq 3_000
          ServerConfig.from_yaml(ServerConfig.from_yaml("port: 8080").to_yaml).port.should eq 8_080
        end

        {1, 65_535}.each do |port|
          context "at the boundary: #{port} in YAML" do
            it "reads it and validates" do
              config = ServerConfig.from_yaml("port: #{port}")
              config.validate!
              config.port.should eq port
            end
          end
        end

        {"0", "-1", "65536"}.each do |port|
          context "just past the boundary: #{port} in YAML" do
            it "raises with the whole message" do
              error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.from_yaml("port: #{port}") }
              error.message.should eq "server.port must be between 1 and 65535, got #{port}"
            end
          end
        end

        context "just past the boundary: 0, -1 and 65536 set in code" do
          it "raises with the whole message from validate! and check_connection_settings!" do
            {0, -1, 65_536}.each do |port|
              config = ServerConfig.new
              config.port = port
              error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
              error.message.should eq "server.port must be between 1 and 65535, got #{port}"
              error = expect_raises(Amber::Exceptions::ConfigurationError) { config.check_connection_settings! }
              error.message.should eq "server.port must be between 1 and 65535, got #{port}"
              error.should_not be_a OverflowError
            end
          end
        end
      end

      describe "server.listen_backlog" do
        it "is a UInt16, 4,096 by default" do
          ServerConfig.new.listen_backlog.should be_a UInt16
          ServerConfig.new.listen_backlog.should eq 4_096_u16
        end

        {1_u16, 65_535_u16}.each do |listen_backlog|
          context "at the boundary: #{listen_backlog}" do
            it "reads it from YAML and validates" do
              config = ServerConfig.from_yaml("listen_backlog: #{listen_backlog}")
              config.validate!
              config.listen_backlog.should eq listen_backlog
            end

            it "validates it set in code" do
              config = ServerConfig.new
              config.listen_backlog = listen_backlog
              config.validate!
              config.listen_backlog.should eq listen_backlog
            end
          end
        end

        {"0", "-1", "65536"}.each do |listen_backlog|
          context "just past the boundary: #{listen_backlog} in YAML" do
            it "raises with the whole message" do
              error = expect_raises(Amber::Exceptions::ConfigurationError) do
                ServerConfig.from_yaml("listen_backlog: #{listen_backlog}")
              end
              error.message.should eq "server.listen_backlog must be between 1 and 65535, got #{listen_backlog}"
            end
          end
        end

        context "just past the boundary: 0 set in code" do
          it "raises with the whole message" do
            config = ServerConfig.new
            config.listen_backlog = 0
            error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
            error.message.should eq "server.listen_backlog must be between 1 and 65535, got 0"
          end
        end
      end

      it "reads the keep-alive, request head, request body and write timeouts from YAML" do
        config = ServerConfig.from_yaml(<<-YAML)
        max_connections: 2000
        keep_alive_timeout_seconds: 60
        keep_alive_timeout_under_pressure_seconds: 5
        request_head_timeout_seconds: 10
        request_body_timeout_seconds: 30
        write_timeout_seconds: 30
        YAML

        config.keep_alive_timeout_seconds.should eq 60
        config.keep_alive_timeout_under_pressure_seconds.should eq 5
        config.request_head_timeout_seconds.should eq 10
        config.request_body_timeout_seconds.should eq 30
        config.write_timeout_seconds.should eq 30
        config.validate!
      end

      it "rejects keep_alive_timeout_under_pressure_seconds without max_connections" do
        config = ServerConfig.new
        config.keep_alive_timeout_under_pressure_seconds = 5
        expect_raises(Amber::Exceptions::ConfigurationError, /keep_alive_timeout_under_pressure_seconds needs server.max_connections above 0/) do
          config.validate!
        end

        config.max_connections = 2_000
        config.validate!
      end

      it "rejects a negative connection timeout" do
        config = ServerConfig.new
        config.keep_alive_timeout_seconds = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /keep_alive_timeout_seconds must be 0/) do
          config.validate!
        end

        config = ServerConfig.new
        config.keep_alive_timeout_under_pressure_seconds = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /keep_alive_timeout_under_pressure_seconds must be 0/) do
          config.validate!
        end

        config = ServerConfig.new
        config.request_head_timeout_seconds = -5
        expect_raises(Amber::Exceptions::ConfigurationError, /request_head_timeout_seconds must be 0/) do
          config.validate!
        end

        config = ServerConfig.new
        config.write_timeout_seconds = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /write_timeout_seconds must be 0/) do
          config.validate!
        end

        config = ServerConfig.new
        config.request_body_timeout_seconds = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /request_body_timeout_seconds must be 0/) do
          config.validate!
        end
      end

      {% for setting in %w[keep_alive_timeout_seconds request_head_timeout_seconds request_body_timeout_seconds write_timeout_seconds] %}
        describe "server.{{setting.id}}" do
          context "at the boundary: 0 (none), the smallest setting" do
            it "validates" do
              config = ServerConfig.new
              config.{{setting.id}} = 0
              config.validate!
              config.{{setting.id}}.should eq 0
            end
          end

          context "at the boundary: Int32::MAX, the largest setting" do
            it "validates" do
              config = ServerConfig.new
              config.{{setting.id}} = Int32::MAX
              config.validate!
              config.{{setting.id}}.should eq Int32::MAX
            end
          end

          context "just past the boundary: -1" do
            it "raises with the whole message" do
              config = ServerConfig.new
              config.{{setting.id}} = -1
              error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
              error.message.should eq "server.{{setting.id}} must be 0 (none) or more, got -1"
            end
          end
        end
      {% end %}

      it "checks connection settings changed after loading, through check_connection_settings!" do
        config = ServerConfig.new
        config.validate!
        config.max_connections = 2_147_483_648_u32
        error = expect_raises(Amber::Exceptions::ConfigurationError) { config.check_connection_settings! }
        error.message.should eq "server.max_connections must be between 0 (no limit) and 2147483647, got 2147483648"
      end

      it "reads gc_max_heap_mib, gc_incremental and gc_pause_target_ms from YAML" do
        config = ServerConfig.from_yaml(<<-YAML)
        gc_max_heap_mib: 320
        gc_incremental: true
        gc_pause_target_ms: 5
        YAML

        config.gc_max_heap_mib.should eq 320
        config.gc_incremental?.should be_true
        config.gc_pause_target_ms.should eq 5
        config.validate!
      end

      it "rejects a negative gc_max_heap_mib or gc_pause_target_ms" do
        config = ServerConfig.new
        config.gc_max_heap_mib = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /gc_max_heap_mib must be 0 or more/) do
          config.validate!
        end
        config = ServerConfig.new
        config.gc_pause_target_ms = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /gc_pause_target_ms must be 0 or more/) do
          config.validate!
        end
      end

      it "rejects a gc_max_heap_mib below gc_initial_heap_mib" do
        config = ServerConfig.new
        config.gc_initial_heap_mib = 64
        config.gc_max_heap_mib = 32
        expect_raises(Amber::Exceptions::ConfigurationError, /gc_max_heap_mib \(32\) must be at least server.gc_initial_heap_mib \(64\)/) do
          config.validate!
        end
      end

      it "rejects a negative gc_free_space_divisor" do
        config = ServerConfig.new
        config.gc_free_space_divisor = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /gc_free_space_divisor must be 0 or more/) do
          config.validate!
        end
      end

      it "raises on invalid port" do
        config = ServerConfig.new
        config.port = 0
        expect_raises(Amber::Exceptions::ConfigurationError, /server\.port/) do
          config.validate!
        end
      end

      it "raises on port over 65535" do
        config = ServerConfig.new
        config.port = 70000
        expect_raises(Amber::Exceptions::ConfigurationError, /server\.port/) do
          config.validate!
        end
      end

      it "raises on invalid process_count" do
        config = ServerConfig.new
        config.process_count = 0
        expect_raises(Amber::Exceptions::ConfigurationError, /server\.process_count/) do
          config.validate!
        end
      end

      it "raises on a negative gc_initial_heap_mib" do
        config = ServerConfig.new
        config.gc_initial_heap_mib = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /server\.gc_initial_heap_mib/) do
          config.validate!
        end
      end

      it "accepts a gc_initial_heap_mib of 0" do
        config = ServerConfig.new
        config.gc_initial_heap_mib = 0
        config.validate!
      end

      it "raises on short secret_key_base" do
        config = ServerConfig.new
        config.secret_key_base = "tooshort"
        expect_raises(Amber::Exceptions::ConfigurationError, /secret_key_base/) do
          config.validate!
        end
      end

      it "allows empty secret_key_base in non-production" do
        config = ServerConfig.new
        config.secret_key_base = ""
        config.validate! # should not raise
      end

      it "raises on empty secret_key_base in production" do
        config = ServerConfig.new
        config.secret_key_base = ""
        expect_refusal_in_production(config, "server.secret_key_base must be set in production")
      end

      it "raises on a secret_key_base of 32 spaces in production" do
        config = ServerConfig.new
        config.secret_key_base = " " * 32
        expect_refusal_in_production(config, "server.secret_key_base must be set in production")
      end

      {"development", nil}.each do |environment|
        it "leaves AMBER_ENV #{environment || "unset"} after a production check" do
          earlier_environment = ENV["AMBER_ENV"]?
          begin
            ENV["AMBER_ENV"] = environment
            expect_refusal_in_production(ServerConfig.new, "server.secret_key_base must be set in production")
            ENV["AMBER_ENV"]?.should eq environment
          ensure
            ENV["AMBER_ENV"] = earlier_environment
          end
        end
      end

      it "passes validation with valid config" do
        config = ServerConfig.new
        config.port = 3000
        config.secret_key_base = "a-very-long-secret-key-that-is-at-least-32-chars"
        config.validate! # should not raise
      end

      context "at the boundary: server.request_slots at its smallest and largest buffer" do
        it "accepts buffer_bytesize 4,096 and 1,048,576 with count 16,384" do
          {RequestSlotsConfig::MIN_BUFFER_BYTESIZE, RequestSlotsConfig::MAX_BUFFER_BYTESIZE}.each do |buffer_bytesize|
            config = ServerConfig.new
            config.request_slots.count = Amber::Server::RequestSlotPool::MAX_COUNT
            config.request_slots.buffer_bytesize = buffer_bytesize
            config.validate!.should be_nil
          end
        end
      end

      context "just past the boundary: server.request_slots one byte outside its buffer range" do
        it "raises ConfigurationError naming server.request_slots.buffer_bytesize" do
          {4_095_u32, 1_048_577_u32}.each do |buffer_bytesize|
            config = ServerConfig.new
            config.request_slots.buffer_bytesize = buffer_bytesize
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.request_slots\.buffer_bytesize/) do
              config.validate!
            end
          end
        end
      end
    end

    describe ".port_within_range" do
      it "returns 3000 as an Int32" do
        ServerConfig.port_within_range(3_000_i64).should eq 3_000
      end

      context "at the boundary: 1 and 65535" do
        it "returns each" do
          ServerConfig.port_within_range(1_i64).should eq 1
          ServerConfig.port_within_range(65_535_i64).should eq 65_535
        end
      end

      context "just past the boundary: 0, -1 and 65536" do
        it "raises with the whole message" do
          {0_i64, -1_i64, 65_536_i64}.each do |port|
            error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.port_within_range(port) }
            error.message.should eq "server.port must be between 1 and 65535, got #{port}"
            error.should_not be_a OverflowError
          end
        end
      end
    end

    describe ".listen_backlog_within_range" do
      it "returns 4,096 as a UInt16" do
        ServerConfig.listen_backlog_within_range(4_096_i64).should eq 4_096_u16
      end

      context "at the boundary: 1 and 65535" do
        it "returns each" do
          ServerConfig.listen_backlog_within_range(1_i64).should eq 1_u16
          ServerConfig.listen_backlog_within_range(65_535_i64).should eq 65_535_u16
        end
      end

      context "just past the boundary: 0" do
        it "raises with the whole message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.listen_backlog_within_range(0_i64) }
          error.message.should eq "server.listen_backlog must be between 1 and 65535, got 0"
        end
      end

      context "just past the boundary: 65536" do
        it "raises with the whole message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.listen_backlog_within_range(65_536_i64) }
          error.message.should eq "server.listen_backlog must be between 1 and 65535, got 65536"
        end
      end
    end

    describe ServerConfig::ListenBacklogConverter do
      describe ".to_yaml" do
        it "writes the backlog as a plain YAML integer" do
          config = ServerConfig.new
          config.listen_backlog = 1_024_u16
          config.to_yaml.should contain "\nlisten_backlog: 1024\n"
        end

        context "at the boundary: 1 and 65535" do
          it "reads back what it wrote" do
            {1_u16, 65_535_u16}.each do |listen_backlog|
              config = ServerConfig.new
              config.listen_backlog = listen_backlog
              ServerConfig.from_yaml(config.to_yaml).listen_backlog.should eq listen_backlog
            end
          end
        end

        context "just past the boundary: 0 set in code" do
          it "writes it, and reading it back raises with the whole message" do
            config = ServerConfig.new
            config.listen_backlog = 0_u16
            yaml = config.to_yaml
            yaml.should contain "listen_backlog: 0"
            error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.from_yaml(yaml) }
            error.message.should eq "server.listen_backlog must be between 1 and 65535, got 0"
          end
        end
      end
    end

    describe ".max_connections_within_range" do
      it "returns 3,000 as a UInt32" do
        ServerConfig.max_connections_within_range(3_000_i64).should eq 3_000_u32
      end

      context "at the boundary: 0 and 2147483647" do
        it "returns each" do
          ServerConfig.max_connections_within_range(0_i64).should eq 0_u32
          ServerConfig.max_connections_within_range(2_147_483_647_i64).should eq 2_147_483_647_u32
        end
      end

      context "just past the boundary: -1" do
        it "raises with the whole message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.max_connections_within_range(-1_i64) }
          error.message.should eq "server.max_connections must be between 0 (no limit) and 2147483647, got -1"
        end
      end

      context "just past the boundary: 2147483648" do
        it "raises with the whole message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.max_connections_within_range(2_147_483_648_i64) }
          error.message.should eq "server.max_connections must be between 0 (no limit) and 2147483647, got 2147483648"
        end
      end
    end

    describe ServerConfig::MaxConnectionsConverter do
      describe ".to_yaml" do
        it "writes the limit as a plain YAML integer" do
          config = ServerConfig.new
          config.max_connections = 3_000_u32
          config.to_yaml.should contain "\nmax_connections: 3000\n"
        end

        context "at the boundary: 0 and 2147483647" do
          it "reads back what it wrote" do
            {0_u32, 2_147_483_647_u32}.each do |max_connections|
              config = ServerConfig.new
              config.max_connections = max_connections
              ServerConfig.from_yaml(config.to_yaml).max_connections.should eq max_connections
            end
          end
        end

        context "just past the boundary: 2147483648 set in code" do
          it "writes it, and reading it back raises with the whole message" do
            config = ServerConfig.new
            config.max_connections = 2_147_483_648_u32
            yaml = config.to_yaml
            yaml.should contain "max_connections: 2147483648"
            error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.from_yaml(yaml) }
            error.message.should eq "server.max_connections must be between 0 (no limit) and 2147483647, got 2147483648"
          end
        end
      end
    end

    describe "#check_connection_settings!" do
      it "passes for default connection, TLS, and request slot settings" do
        ServerConfig.new.check_connection_settings!.should be_nil
      end

      context "at the boundary: request_slots buffer_bytesize 4,096 and 1,048,576" do
        it "accepts both buffer bounds" do
          {RequestSlotsConfig::MIN_BUFFER_BYTESIZE, RequestSlotsConfig::MAX_BUFFER_BYTESIZE}.each do |buffer_bytesize|
            config = ServerConfig.new
            config.request_slots.buffer_bytesize = buffer_bytesize
            config.check_connection_settings!.should be_nil
          end
        end
      end

      context "just past the boundary: invalid request_slots buffer_bytesize or count" do
        it "raises ConfigurationError for buffer_bytesize 0 or 4,095 and count 0" do
          {0_u32, RequestSlotsConfig::MIN_BUFFER_BYTESIZE - 1}.each do |buffer_bytesize|
            config = ServerConfig.new
            config.request_slots.buffer_bytesize = buffer_bytesize
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.request_slots\.buffer_bytesize/) do
              config.check_connection_settings!
            end
          end

          bad_count = ServerConfig.new
          bad_count.request_slots.count = 0
          expect_raises(Amber::Exceptions::ConfigurationError, /server\.request_slots\.count/) do
            bad_count.check_connection_settings!
          end
        end
      end

      it "passes startup with the preset when http2.max_concurrent_streams is left out" do
        config = ServerConfig.from_yaml("http2: {}")
        config.check_connection_settings!.should be_nil
        config.http2.max_concurrent_streams.should be_nil
      end

      it "accepts http2.max_concurrent_streams 1 and 1,000,000 at startup" do
        {1, 1_000_000}.each do |count|
          config = ServerConfig.from_yaml("http2:\n  max_concurrent_streams: #{count}\n")
          config.check_connection_settings!.should be_nil
          config.validate!.should be_nil
        end
      end

      {0, 1_000_001}.each do |count|
        it "refuses http2.max_concurrent_streams #{count} at startup as full validation does, naming it once" do
          config = ServerConfig.from_yaml("http2:\n  max_concurrent_streams: #{count}\n")
          message = "Configuration errors:\n" \
                    "  - server.http2.max_concurrent_streams must be between 1 and 1000000, got #{count}"
          at_startup = expect_raises(Amber::Exceptions::ConfigurationError) { config.check_connection_settings! }
          at_startup.message.should eq message
          validated = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          validated.message.should eq message
        end
      end

      it "accepts http2.header_table_size 0 and 65,536 at startup" do
        {0, 65_536}.each do |bytes|
          config = ServerConfig.new
          config.http2.header_table_size = bytes
          config.check_connection_settings!.should be_nil
        end
      end

      {-1, 65_537}.each do |bytes|
        it "refuses http2.header_table_size #{bytes} at startup" do
          config = ServerConfig.new
          config.http2.header_table_size = bytes
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.check_connection_settings! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - server.http2.header_table_size must be between 0 and 65536, got #{bytes}"
        end
      end

      it "names the connection settings first and each refused HTTP/2 setting after them, as full validation does" do
        config = ServerConfig.new
        config.write_timeout_seconds = -1
        config.request_slots.count = 0
        config.http2.max_concurrent_streams = 0
        config.http2.max_streams_per_connection = 0
        message = "Configuration errors:\n" \
                  "  - server.write_timeout_seconds must be 0 (none) or more, got -1\n" \
                  "  - server.request_slots.count must be between 1 and 16384, got 0\n" \
                  "  - server.http2.max_concurrent_streams must be between 1 and 1000000, got 0\n" \
                  "  - server.http2.max_streams_per_connection must be positive, got 0"
        at_startup = expect_raises(Amber::Exceptions::ConfigurationError) { config.check_connection_settings! }
        at_startup.message.should eq message
        validated = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
        validated.message.should eq message
      end
    end
  end

  describe SSLConfig do
    describe "#is_enabled?" do
      it "returns false when both files are nil" do
        config = SSLConfig.new
        config.is_enabled?.should be_false
      end

      it "returns false when only key_file is set" do
        config = SSLConfig.new
        config.key_file = "/path/to/key.pem"
        config.is_enabled?.should be_false
      end

      it "returns true when both files are set" do
        config = SSLConfig.new
        config.key_file = "/path/to/key.pem"
        config.cert_file = "/path/to/cert.pem"
        config.is_enabled?.should be_true
      end
    end

    describe "TLS settings" do
      it "prefers AES-128-GCM and X25519MLKEM768 and sends one session ticket by default" do
        config = SSLConfig.new
        config.list_of_cipher_suites.first.should eq "TLS_AES_128_GCM_SHA256"
        config.list_of_key_exchange_groups.should eq ["X25519MLKEM768", "x25519", "secp256r1"]
        config.session_ticket_count.should eq 1
        config.validate!
      end

      it "reads cipher_suites, key_exchange_groups and session_ticket_count from YAML" do
        config = SSLConfig.from_yaml(<<-YAML)
        cipher_suites: ["TLS_CHACHA20_POLY1305_SHA256"]
        key_exchange_groups: ["secp256r1"]
        session_ticket_count: 0
        YAML

        config.list_of_cipher_suites.should eq ["TLS_CHACHA20_POLY1305_SHA256"]
        config.list_of_key_exchange_groups.should eq ["secp256r1"]
        config.session_ticket_count.should eq 0
      end

      it "rejects a cipher suite Amber's TLS cannot run" do
        config = SSLConfig.new
        config.list_of_cipher_suites = ["TLS_RSA_WITH_AES_128_CBC_SHA"]
        expect_raises(Amber::Exceptions::ConfigurationError, /cipher_suites entry "TLS_RSA_WITH_AES_128_CBC_SHA"/) do
          config.validate!
        end
      end

      it "accepts X25519MLKEM768 as a key exchange group" do
        config = SSLConfig.from_yaml(%(key_exchange_groups: ["X25519MLKEM768", "x25519"]))
        config.list_of_key_exchange_groups.should eq ["X25519MLKEM768", "x25519"]
        config.validate!
      end

      it "rejects a key exchange group Amber's TLS cannot run" do
        config = SSLConfig.new
        config.list_of_key_exchange_groups = ["x448"]
        expect_raises(Amber::Exceptions::ConfigurationError, /key_exchange_groups entry "x448"/) do
          config.validate!
        end
      end

      it "rejects an empty key exchange group list" do
        config = SSLConfig.new
        config.list_of_key_exchange_groups = [] of String
        expect_raises(Amber::Exceptions::ConfigurationError, /key_exchange_groups must name at least one/) do
          config.validate!
        end
      end

      it "rejects a session ticket count above 16" do
        config = SSLConfig.new
        config.session_ticket_count = 17
        expect_raises(Amber::Exceptions::ConfigurationError, /session_ticket_count must be between 0 and 16/) do
          config.validate!
        end
      end

      it "is checked when the server settings are validated" do
        config = ServerConfig.new
        config.ssl.session_ticket_count = -1
        expect_raises(Amber::Exceptions::ConfigurationError, /session_ticket_count/) do
          config.validate!
        end
      end
    end
  end
end

describe "server.trusted_proxies and the block that holds every IPv4 address" do
  whole_block_refusal = "server.trusted_proxies entry \"::ffff:0:0/96\" trusts every address, so any client could " \
                        "choose its own scheme and address; list the proxy's own addresses or network instead"
  low_half = Socket::IPAddress.new("127.255.255.255", 0)
  high_half = Socket::IPAddress.new("128.0.0.0", 0)

  context "at the boundary: a prefix length of 97, half of the IPv4 addresses" do
    it "is accepted from YAML and by assignment" do
      loaded = Amber::Configuration::ServerConfig.from_yaml(%(trusted_proxies: ["::ffff:0:0/97"]))
      assigned = Amber::Configuration::ServerConfig.new
      assigned.trusted_proxies = ["::ffff:0:0/97"]

      {loaded, assigned}.each do |config|
        config.trusted_proxies.should eq ["::ffff:0:0/97"]
        config.trusted_proxy_networks.first.includes?(low_half).should be_true
        config.trusted_proxy_networks.first.includes?(high_half).should be_false
      end
    end
  end

  context "just past the boundary: a prefix length of 96, all of them" do
    it "is refused from YAML" do
      error = expect_raises(Amber::Exceptions::ConfigurationError, whole_block_refusal) do
        Amber::Configuration::ServerConfig.from_yaml(%(trusted_proxies: ["::ffff:0:0/96"]))
      end
      error.message.should eq whole_block_refusal
    end

    it "is refused by assignment, which keeps the earlier list" do
      config = Amber::Configuration::ServerConfig.new
      config.trusted_proxies = ["::ffff:0:0/97"]
      error = expect_raises(Amber::Exceptions::ConfigurationError, whole_block_refusal) { config.trusted_proxies = ["::ffff:0:0/96"] }
      error.message.should eq whole_block_refusal
      config.trusted_proxies.should eq ["::ffff:0:0/97"]
      config.trusted_proxy_networks.first.includes?(high_half).should be_false
    end
  end

  it "trusts loopback only when the setting is omitted" do
    config = Amber::Configuration::ServerConfig.from_yaml("port: 3000")
    config.trusted_proxies.should eq ["127.0.0.0/8", "::1"]
    config.trusted_proxy_networks.any?(&.includes?(low_half)).should be_true
    config.trusted_proxy_networks.any?(&.includes?(high_half)).should be_false
  end
end
