require "../../spec_helper"

# Sets env vars (nil removes one) for the block, then restores what each held
# before, also when the block raises.
private def with_env(vars : Hash(String, String) | Hash(String, Nil), &)
  previous = vars.keys.map { |name| {name, ENV[name]?} }
  vars.each { |name, value| ENV[name] = value }
  yield
ensure
  previous.try(&.each { |name, value| ENV[name] = value })
end

struct SpecOverrideSmtpConfig
  include YAML::Serializable

  property host : String = "localhost"
  property port : Int32 = 25

  def initialize
  end
end

struct SpecOverrideConfig
  include YAML::Serializable

  property api_key : String = "agentc-placeholder:spec-default-key"
  property timeout : Int32 = 30
  property? enabled : Bool = false
  property webhook_secret : String? = nil

  @[YAML::Field(key: "base-url")]
  property base_url : String = "https://example.com"

  property smtp : SpecOverrideSmtpConfig = SpecOverrideSmtpConfig.new

  # Absent from the serialized section until something sets it.
  property relay : SpecOverrideSmtpConfig? = nil

  property interval_seconds : Float64 = 1.5

  # Read from YAML but never written back out.
  @[YAML::Field(ignore_serialize: true)]
  property signing_secret : String = "agentc-placeholder:spec-default-signing-secret"

  def initialize
  end
end

# A converter that rejects some values with an error quoting them, as an
# application's own converter might.
module SpecOverrideQuotingConverter
  def self.from_yaml(ctx : YAML::ParseContext, node : YAML::Nodes::Node) : String
    value = String.new(ctx, node)
    raise ArgumentError.new("rejected #{value}") if value.starts_with?("agentc-placeholder:rejected")
    value
  end

  def self.to_yaml(value : String, yaml : YAML::Nodes::Builder) : Nil
    value.to_yaml(yaml)
  end
end

struct SpecOverrideConvertedConfig
  include YAML::Serializable

  @[YAML::Field(converter: SpecOverrideQuotingConverter)]
  property api_token : String = ""

  def initialize
  end
end

# Reads a value but cannot write one, as a deserialization-only
# converter may.
module SpecOverrideReadOnlyConverter
  def self.from_yaml(ctx : YAML::ParseContext, node : YAML::Nodes::Node) : String
    String.new(ctx, node)
  end
end

# Writes a value only by raising an error that quotes it.
module SpecOverrideQuotingWriter
  def self.from_yaml(ctx : YAML::ParseContext, node : YAML::Nodes::Node) : String
    String.new(ctx, node)
  end

  def self.to_yaml(value : String, yaml : YAML::Nodes::Builder) : Nil
    raise ArgumentError.new("cannot write #{value}")
  end
end

# Registering this type compiles only if the default writer leaves out
# fields it cannot write.
struct SpecOverrideReadOnlyFieldsConfig
  include YAML::Serializable

  @[YAML::Field(converter: SpecOverrideReadOnlyConverter, ignore_serialize: true)]
  property hint : String = "declared-hint"

  @[YAML::Field(converter: SpecOverrideReadOnlyConverter)]
  property label : String = "declared-label"

  property timeout : Int32 = 1

  def initialize
  end
end

struct SpecOverrideQuotingDefaultConfig
  include YAML::Serializable

  @[YAML::Field(converter: SpecOverrideQuotingWriter)]
  property token : String = "agentc-placeholder:spec-quoted-default"

  property timeout : Int32 = 1

  def initialize
  end
end

struct SpecOverrideHashConfig
  include YAML::Serializable

  property labels : Hash(String, String) = {} of String => String

  def initialize
  end
end

struct SpecOverrideNullableHashConfig
  include YAML::Serializable

  property urls : Hash(String, String?) = {"primary" => "https://old.example", "backup" => nil}
  property tags : Array(String?) = ["alpha", nil]

  def initialize
  end
end

struct SpecOverrideQuotingHashConfig
  include YAML::Serializable

  @[YAML::Field(converter: SpecOverrideQuotingWriter)]
  property token : String = "agentc-placeholder:spec-quoted-default"

  property labels : Hash(String, String) = {} of String => String

  def initialize
  end
end

struct SpecOverrideRatesConfig
  include YAML::Serializable

  property rates : Hash(String, Float64) = {} of String => Float64

  def initialize
  end
end

struct SpecOverrideNilDefaultConfig
  include YAML::Serializable

  property region : String? = "us-east"
  property timeout : Int32 = 1

  def initialize
  end
end

class SpecOverrideTreeConfig
  include YAML::Serializable

  property label : String = "root"
  property child : SpecOverrideTreeConfig? = nil

  def initialize
  end
end

# Registers a custom section and returns an AppConfig without its YAML,
# as the loader leaves a section the environment file does not define.
private def app_config_with_custom_section(section : String) : Amber::Configuration::AppConfig
  Amber::Configuration.register_custom(section, SpecOverrideConfig.new)
  Amber::Configuration::AppConfig.new
end

module Amber::Configuration
  describe EnvOverride do
    describe ".apply_all" do
      it "overrides security_headers.frame_options from AMBER_SECURITY_HEADERS_FRAME_OPTIONS" do
        with_env({"AMBER_SECURITY_HEADERS_FRAME_OPTIONS" => "SAMEORIGIN"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.security_headers.frame_options.should eq "SAMEORIGIN"
        end
      end

      it "overrides every security_headers key from its AMBER_SECURITY_HEADERS_ variable" do
        with_env({
          "AMBER_SECURITY_HEADERS_CONTENT_TYPE_OPTIONS"       => "nosniff-test",
          "AMBER_SECURITY_HEADERS_CONTENT_SECURITY_POLICY"    => "frame-ancestors 'self'",
          "AMBER_SECURITY_HEADERS_REFERRER_POLICY"            => "no-referrer",
          "AMBER_SECURITY_HEADERS_PERMISSIONS_POLICY"         => "camera=(self)",
          "AMBER_SECURITY_HEADERS_CROSS_ORIGIN_OPENER_POLICY" => "same-origin-allow-popups",
          "AMBER_SECURITY_HEADERS_STRICT_TRANSPORT_SECURITY"  => "max-age=600",
        }) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          security_headers = config.security_headers
          security_headers.content_type_options.should eq "nosniff-test"
          security_headers.content_security_policy.should eq "frame-ancestors 'self'"
          security_headers.referrer_policy.should eq "no-referrer"
          security_headers.permissions_policy.should eq "camera=(self)"
          security_headers.cross_origin_opener_policy.should eq "same-origin-allow-popups"
          security_headers.strict_transport_security.should eq "max-age=600"
        end
      end

      it "turns a security header off with an empty AMBER_SECURITY_HEADERS_ value" do
        with_env({"AMBER_SECURITY_HEADERS_STRICT_TRANSPORT_SECURITY" => ""}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.security_headers.sends_strict_transport_security?.should be_false
        end
      end

      it "overrides server.host from AMBER_SERVER_HOST" do
        with_env({"AMBER_SERVER_HOST" => "0.0.0.0"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.host.should eq "0.0.0.0"
        end
      end

      it "overrides server.trusted_proxies from AMBER_SERVER_TRUSTED_PROXIES" do
        with_env({"AMBER_SERVER_TRUSTED_PROXIES" => "127.0.0.1, 10.0.0.0/8"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.trusted_proxies.should eq ["127.0.0.1", "10.0.0.0/8"]
        end
      end

      it "trusts no proxy when AMBER_SERVER_TRUSTED_PROXIES is empty" do
        with_env({"AMBER_SERVER_TRUSTED_PROXIES" => ""}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.trusted_proxies.should be_empty
        end
      end

      it "overrides server.trusted_proxy_headers from AMBER_SERVER_TRUSTED_PROXY_HEADERS" do
        with_env({"AMBER_SERVER_TRUSTED_PROXY_HEADERS" => "forwarded"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.reads_forwarded_header?.should be_true
        end
      end

      it "rejects an unknown AMBER_SERVER_TRUSTED_PROXY_HEADERS value" do
        with_env({"AMBER_SERVER_TRUSTED_PROXY_HEADERS" => "x-real-ip"}) do
          expect_raises(Amber::Exceptions::ConfigurationError, /trusted_proxy_headers/) do
            EnvOverride.apply_all(AppConfig.new)
          end
        end
      end

      it "rejects an AMBER_SERVER_TRUSTED_PROXIES entry that trusts every address" do
        with_env({"AMBER_SERVER_TRUSTED_PROXIES" => "0.0.0.0/0"}) do
          expect_raises(Amber::Exceptions::ConfigurationError, /trusts every address/) do
            EnvOverride.apply_all(AppConfig.new)
          end
        end
      end

      it "overrides server.unix_socket from AMBER_SERVER_UNIX_SOCKET" do
        with_env({"AMBER_SERVER_UNIX_SOCKET" => "/run/app.sock"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.unix_socket.should eq "/run/app.sock"
        end
      end

      it "overrides server.port from AMBER_SERVER_PORT" do
        with_env({"AMBER_SERVER_PORT" => "8080"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.port.should eq 8080
        end
      end

      it "overrides server.port_reuse from AMBER_SERVER_PORT_REUSE" do
        with_env({"AMBER_SERVER_PORT_REUSE" => "false"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.port_reuse.should be_false
        end
      end

      it "overrides server.process_count from AMBER_SERVER_PROCESS_COUNT" do
        with_env({"AMBER_SERVER_PROCESS_COUNT" => "4"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.process_count.should eq 4
        end
      end

      it "overrides the connection settings from AMBER_SERVER_LISTEN_BACKLOG, AMBER_SERVER_MAX_CONNECTIONS and AMBER_SERVER_GC_FREE_SPACE_DIVISOR" do
        with_env({"AMBER_SERVER_LISTEN_BACKLOG" => "2048", "AMBER_SERVER_MAX_CONNECTIONS" => "8000", "AMBER_SERVER_GC_FREE_SPACE_DIVISOR" => "1"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.listen_backlog.should eq 2_048
          config.server.max_connections.should eq 8_000
          config.server.gc_free_space_divisor.should eq 1
        end
      end

      describe "AMBER_SERVER_PORT" do
        {"1" => 1, "65535" => 65_535}.each do |value, port|
          context "at the boundary: #{value}" do
            it "sets server.port" do
              with_env({"AMBER_SERVER_PORT" => value}) do
                config = AppConfig.new
                EnvOverride.apply_all(config)
                config.server.port.should eq port
              end
            end
          end
        end

        {"0", "-1", "65536", "70000"}.each do |value|
          context "just past the boundary: #{value}" do
            it "raises with the whole message" do
              with_env({"AMBER_SERVER_PORT" => value}) do
                config = AppConfig.new
                error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(config) }
                error.message.should eq "server.port must be between 1 and 65535, got #{value}"
              end
            end
          end
        end
      end

      describe "AMBER_SERVER_LISTEN_BACKLOG" do
        {"1" => 1_u16, "65535" => 65_535_u16}.each do |value, listen_backlog|
          context "at the boundary: #{value}" do
            it "sets server.listen_backlog" do
              with_env({"AMBER_SERVER_LISTEN_BACKLOG" => value}) do
                config = AppConfig.new
                EnvOverride.apply_all(config)
                config.server.listen_backlog.should eq listen_backlog
              end
            end
          end
        end

        {"0", "-1", "65536"}.each do |value|
          context "just past the boundary: #{value}" do
            it "raises with the whole message" do
              with_env({"AMBER_SERVER_LISTEN_BACKLOG" => value}) do
                config = AppConfig.new
                error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(config) }
                error.message.should eq "server.listen_backlog must be between 1 and 65535, got #{value}"
              end
            end
          end
        end
      end

      describe "AMBER_SERVER_MAX_CONNECTIONS" do
        {"0" => 0_u32, "2147483647" => 2_147_483_647_u32}.each do |value, max_connections|
          context "at the boundary: #{value}" do
            it "sets server.max_connections" do
              with_env({"AMBER_SERVER_MAX_CONNECTIONS" => value}) do
                config = AppConfig.new
                config.server.max_connections = 7_u32
                EnvOverride.apply_all(config)
                config.server.max_connections.should eq max_connections
              end
            end
          end
        end

        {"-1", "2147483648"}.each do |value|
          context "just past the boundary: #{value}" do
            it "raises with the whole message" do
              with_env({"AMBER_SERVER_MAX_CONNECTIONS" => value}) do
                config = AppConfig.new
                error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(config) }
                error.message.should eq "server.max_connections must be between 0 (no limit) and 2147483647, got #{value}"
              end
            end
          end
        end
      end

      it "overrides the connection timeouts from AMBER_SERVER_KEEP_ALIVE_, _REQUEST_HEAD_, _REQUEST_BODY_ and _WRITE_TIMEOUT_SECONDS" do
        with_env({"AMBER_SERVER_KEEP_ALIVE_TIMEOUT_SECONDS" => "45", "AMBER_SERVER_REQUEST_HEAD_TIMEOUT_SECONDS" => "8", "AMBER_SERVER_REQUEST_BODY_TIMEOUT_SECONDS" => "20", "AMBER_SERVER_WRITE_TIMEOUT_SECONDS" => "25"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.keep_alive_timeout_seconds.should eq 45
          config.server.request_head_timeout_seconds.should eq 8
          config.server.request_body_timeout_seconds.should eq 20
          config.server.write_timeout_seconds.should eq 25
        end
      end

      it "overrides the keep-alive timeout under pressure from AMBER_SERVER_KEEP_ALIVE_TIMEOUT_UNDER_PRESSURE_SECONDS" do
        with_env({"AMBER_SERVER_KEEP_ALIVE_TIMEOUT_UNDER_PRESSURE_SECONDS" => "5"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.keep_alive_timeout_under_pressure_seconds.should eq 5
        end
      end

      it "overrides the TLS settings from AMBER_SERVER_SSL_CIPHER_SUITES, _KEY_EXCHANGE_GROUPS and _SESSION_TICKET_COUNT" do
        with_env({"AMBER_SERVER_SSL_CIPHER_SUITES"        => "TLS_AES_256_GCM_SHA384, TLS_AES_128_GCM_SHA256",
                  "AMBER_SERVER_SSL_KEY_EXCHANGE_GROUPS"  => "secp256r1",
                  "AMBER_SERVER_SSL_SESSION_TICKET_COUNT" => "2"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.ssl.list_of_cipher_suites.should eq ["TLS_AES_256_GCM_SHA384", "TLS_AES_128_GCM_SHA256"]
          config.server.ssl.list_of_key_exchange_groups.should eq ["secp256r1"]
          config.server.ssl.session_ticket_count.should eq 2
        end
      end

      it "overrides server.tcp_nodelay from AMBER_SERVER_TCP_NODELAY" do
        with_env({"AMBER_SERVER_TCP_NODELAY" => "false"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.tcp_nodelay?.should be_false
        end
      end

      it "overrides the collector settings from AMBER_SERVER_GC_MAX_HEAP_MIB, _GC_INCREMENTAL and _GC_PAUSE_TARGET_MS" do
        with_env({"AMBER_SERVER_GC_MAX_HEAP_MIB" => "320", "AMBER_SERVER_GC_INCREMENTAL" => "true", "AMBER_SERVER_GC_PAUSE_TARGET_MS" => "5"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.gc_max_heap_mib.should eq 320
          config.server.gc_incremental?.should be_true
          config.server.gc_pause_target_ms.should eq 5
        end
      end

      it "overrides server.gc_initial_heap_mib from AMBER_SERVER_GC_INITIAL_HEAP_MIB" do
        with_env({"AMBER_SERVER_GC_INITIAL_HEAP_MIB" => "48"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.gc_initial_heap_mib.should eq 48
        end
      end

      it "overrides server.secret_key_base from AMBER_SERVER_SECRET_KEY_BASE" do
        with_env({"AMBER_SERVER_SECRET_KEY_BASE" => "env-secret"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.secret_key_base.should eq "env-secret"
        end
      end

      it "overrides database.url from AMBER_DATABASE_URL" do
        with_env({"AMBER_DATABASE_URL" => "postgres://prod:5432/db"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.database.url.should eq "postgres://prod:5432/db"
        end
      end

      it "supports the ecosystem-standard DATABASE_URL" do
        with_env({"DATABASE_URL" => "postgres://platform:5432/app"}) do
          config = AppConfig.new
          result = EnvOverride.apply_all(config)
          result.database.url.should eq("postgres://platform:5432/app")
        end
      end

      it "prefers AMBER_DATABASE_URL when both database variables are set" do
        with_env({
          "DATABASE_URL"       => "postgres://platform:5432/app",
          "AMBER_DATABASE_URL" => "postgres://amber:5432/app",
        }) do
          config = AppConfig.new
          result = EnvOverride.apply_all(config)
          result.database.url.should eq("postgres://amber:5432/app")
        end
      end

      it "overrides session.store from AMBER_SESSION_STORE" do
        with_env({"AMBER_SESSION_STORE" => "encrypted_cookie"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.session.store.should eq "encrypted_cookie"
        end
      end

      it "overrides session.max_memory_sessions from AMBER_SESSION_MAX_MEMORY_SESSIONS" do
        # The memory session adapter's size limit is a typed setting like the rest.
        with_env({"AMBER_SESSION_MAX_MEMORY_SESSIONS" => "2500"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.session.max_memory_sessions.should eq 2500
        end
      end

      it "overrides logging.severity from AMBER_LOGGING_SEVERITY" do
        with_env({"AMBER_LOGGING_SEVERITY" => "error"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.logging.severity.should eq "error"
        end
      end

      it "overrides logging.colorize from AMBER_LOGGING_COLORIZE" do
        with_env({"AMBER_LOGGING_COLORIZE" => "false"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.logging.colorize.should be_false
        end
      end

      it "overrides jobs.workers from AMBER_JOBS_WORKERS" do
        with_env({"AMBER_JOBS_WORKERS" => "8"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.jobs.workers.should eq 8
        end
      end

      it "overrides jobs.auto_start from AMBER_JOBS_AUTO_START" do
        with_env({"AMBER_JOBS_AUTO_START" => "true"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.jobs.auto_start.should be_true
        end
      end

      it "overrides jobs.polling_interval_seconds from env var" do
        with_env({"AMBER_JOBS_POLLING_INTERVAL_SECONDS" => "2.5"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.jobs.polling_interval_seconds.should eq 2.5
        end
      end

      it "overrides jobs.max_retained_jobs from AMBER_JOBS_MAX_RETAINED_JOBS, and refuses 0, 10001, -1 and 70000" do
        with_env({"AMBER_JOBS_MAX_RETAINED_JOBS" => "250"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.jobs.max_retained_jobs.should eq 250_u16
        end
        ["0", "10001", "-1", "70000"].each do |written|
          with_env({"AMBER_JOBS_MAX_RETAINED_JOBS" => written}) do
            expect_raises(Amber::Exceptions::ConfigurationError, "jobs.max_retained_jobs must be between 1 and 10000, got #{written}") do
              EnvOverride.apply_all(AppConfig.new)
            end
          end
        end
      end

      it "overrides mailer.adapter from AMBER_MAILER_ADAPTER" do
        with_env({"AMBER_MAILER_ADAPTER" => "smtp"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.mailer.adapter.should eq "smtp"
        end
      end

      it "overrides mailer.smtp.host from AMBER_MAILER_SMTP_HOST" do
        with_env({"AMBER_MAILER_SMTP_HOST" => "smtp.gmail.com"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.mailer.smtp.host.should eq "smtp.gmail.com"
        end
      end

      it "overrides mailer.smtp.port from AMBER_MAILER_SMTP_PORT" do
        with_env({"AMBER_MAILER_SMTP_PORT" => "465"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.mailer.smtp.port.should eq 465
        end
      end

      it "overrides mailer.smtp.use_tls from AMBER_MAILER_SMTP_USE_TLS" do
        with_env({"AMBER_MAILER_SMTP_USE_TLS" => "false"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.mailer.smtp.use_tls.should be_false
        end
      end

      it "reads true and false spellings of AMBER_MAILER_SMTP_USE_TLS in any letter case" do
        {"true" => true, "1" => true, "YES" => true, "False" => false, "0" => false, "no" => false}.each do |text, expected|
          with_env({"AMBER_MAILER_SMTP_USE_TLS" => text}) do
            config = AppConfig.new
            config.mailer.smtp.use_tls = !expected
            EnvOverride.apply_all(config)
            config.mailer.smtp.use_tls.should eq expected
          end
        end
      end

      it "keeps the earlier use_tls when AMBER_MAILER_SMTP_USE_TLS is blank" do
        ["", "  "].each do |text|
          with_env({"AMBER_MAILER_SMTP_USE_TLS" => text}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            config.mailer.smtp.use_tls.should be_true
          end
        end
      end

      it "refuses any other AMBER_MAILER_SMTP_USE_TLS" do
        ["ture", "on", "2"].each do |text|
          with_env({"AMBER_MAILER_SMTP_USE_TLS" => text}) do
            expect_raises(Amber::Exceptions::ConfigurationError, /AMBER_MAILER_SMTP_USE_TLS must be true/) do
              EnvOverride.apply_all(AppConfig.new)
            end
          end
        end
      end

      it "reads true and false spellings of AMBER_MAILER_SMTP_USE_IMPLICIT_TLS in any letter case" do
        {"true" => true, "1" => true, "YES" => true, "False" => false, "0" => false, "no" => false}.each do |text, expected|
          with_env({"AMBER_MAILER_SMTP_USE_IMPLICIT_TLS" => text}) do
            config = AppConfig.new
            config.mailer.smtp.use_implicit_tls = !expected
            EnvOverride.apply_all(config)
            config.mailer.smtp.use_implicit_tls.should eq expected
          end
        end
      end

      it "keeps the earlier use_implicit_tls when AMBER_MAILER_SMTP_USE_IMPLICIT_TLS is blank" do
        ["", "  "].each do |text|
          with_env({"AMBER_MAILER_SMTP_USE_IMPLICIT_TLS" => text}) do
            config = AppConfig.new
            config.mailer.smtp.use_implicit_tls = true
            EnvOverride.apply_all(config)
            config.mailer.smtp.use_implicit_tls.should be_true
          end
        end
      end

      it "refuses any other AMBER_MAILER_SMTP_USE_IMPLICIT_TLS" do
        ["ture", "on", "2"].each do |text|
          with_env({"AMBER_MAILER_SMTP_USE_IMPLICIT_TLS" => text}) do
            expect_raises(Amber::Exceptions::ConfigurationError, /AMBER_MAILER_SMTP_USE_IMPLICIT_TLS must be true/) do
              EnvOverride.apply_all(AppConfig.new)
            end
          end
        end
      end

      it "overrides pubsub.adapter from AMBER_PUBSUB_ADAPTER" do
        with_env({"AMBER_PUBSUB_ADAPTER" => "redis"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.pubsub.adapter.should eq "redis"
        end
      end

      it "overrides app name from AMBER_NAME" do
        with_env({"AMBER_NAME" => "overridden_app"}) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.name.should eq "overridden_app"
        end
      end

      it "does not override when env var is not set" do
        # Make sure no AMBER_SERVER_HOST is set
        ENV.delete("AMBER_SERVER_HOST")

        config = AppConfig.new
        config.server.host = "original_host"
        EnvOverride.apply_all(config)
        config.server.host.should eq "original_host"
      end

      it "handles boolean parsing for various true values" do
        ["true", "1", "yes", "TRUE", "Yes"].each do |true_val|
          with_env({"AMBER_JOBS_AUTO_START" => true_val}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            config.jobs.auto_start.should be_true
          end
        end
      end

      it "handles boolean parsing for false values" do
        ["false", "0", "no", "anything"].each do |false_val|
          with_env({"AMBER_JOBS_AUTO_START" => false_val}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            config.jobs.auto_start.should be_false
          end
        end
      end

      context "with a custom section whose name holds characters other than A-Z and 0-9" do
        it "spells each of them as _ in the variable name, after upcasing" do
          with_env({"AMBER_SPEC_OVERRIDE_V2_API_KEY" => "agentc-placeholder:dashed-key"}) do
            config = app_config_with_custom_section("spec-override.v2")
            EnvOverride.apply_all(config)
            config.custom(:"spec-override.v2", SpecOverrideConfig).api_key.should eq "agentc-placeholder:dashed-key"
          end
        end

        it "replaces a non-ASCII letter with one _ per character" do
          with_env({"AMBER_SPEC__N__API_KEY" => "agentc-placeholder:unicode-key"}) do
            config = app_config_with_custom_section("spec_ünï")
            EnvOverride.apply_all(config)
            config.custom(:"spec_ünï", SpecOverrideConfig).api_key.should eq "agentc-placeholder:unicode-key"
          end
        end
      end

      context "with a registered custom section" do
        it "overrides a String field from AMBER_{SECTION}_{KEY}" do
          with_env({"AMBER_SPEC_OVERRIDE_API_KEY" => "agentc-placeholder:spec-env-key"}) do
            config = app_config_with_custom_section("spec_override")
            EnvOverride.apply_all(config)
            config.custom(:spec_override, SpecOverrideConfig).api_key.should eq "agentc-placeholder:spec-env-key"
          end
        end

        it "converts Int32 and Bool fields from their plain text" do
          vars = {"AMBER_SPEC_OVERRIDE_TIMEOUT" => "90", "AMBER_SPEC_OVERRIDE_ENABLED" => "true"}
          with_env(vars) do
            config = app_config_with_custom_section("spec_override")
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override, SpecOverrideConfig)
            section.timeout.should eq 90
            section.enabled?.should be_true
          end
        end

        it "reaches a nilable field whose value is nil" do
          with_env({"AMBER_SPEC_OVERRIDE_WEBHOOK_SECRET" => "agentc-placeholder:spec-webhook-secret"}) do
            config = app_config_with_custom_section("spec_override")
            EnvOverride.apply_all(config)
            config.custom(:spec_override, SpecOverrideConfig).webhook_secret.should eq "agentc-placeholder:spec-webhook-secret"
          end
        end

        it "names the variable after the YAML key, with other characters as underscores" do
          with_env({"AMBER_SPEC_OVERRIDE_BASE_URL" => "https://env.example.com"}) do
            config = app_config_with_custom_section("spec_override")
            EnvOverride.apply_all(config)
            config.custom(:spec_override, SpecOverrideConfig).base_url.should eq "https://env.example.com"
          end
        end

        it "overrides a nested section from AMBER_{SECTION}_{SUBSECTION}_{KEY}" do
          with_env({"AMBER_SPEC_OVERRIDE_SMTP_PORT" => "587"}) do
            config = app_config_with_custom_section("spec_override")
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override, SpecOverrideConfig)
            section.smtp.port.should eq 587
            section.smtp.host.should eq "localhost"
          end
        end

        it "keeps values from YAML when no variable is set" do
          Amber::Configuration.register_custom("spec_override_yaml", SpecOverrideConfig.new)
          config = AppConfig.new
          config.custom_configs["spec_override_yaml"] = "api_key: yaml-key\ntimeout: 45"
          EnvOverride.apply_all(config)
          section = config.custom(:spec_override_yaml, SpecOverrideConfig)
          section.api_key.should eq "yaml-key"
          section.timeout.should eq 45
        end

        it "raises a ConfigurationError naming the variable, not the value, on a type mismatch" do
          with_env({"AMBER_SPEC_OVERRIDE_TIMEOUT" => "not-a-number-secret"}) do
            config = app_config_with_custom_section("spec_override")
            error = expect_raises(Amber::Exceptions::ConfigurationError, /AMBER_SPEC_OVERRIDE_TIMEOUT/) do
              EnvOverride.apply_all(config)
            end
            error.message.should eq "AMBER_SPEC_OVERRIDE_TIMEOUT: value does not fit the field type in the spec_override section"
            error.message.to_s.should_not contain "not-a-number-secret"
          end
        end

        it "keeps an empty String override as empty text, not nil" do
          with_env({"AMBER_SPEC_OVERRIDE_WEBHOOK_SECRET" => "", "AMBER_SPEC_OVERRIDE_API_KEY" => "null"}) do
            config = app_config_with_custom_section("spec_override")
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override, SpecOverrideConfig)
            section.webhook_secret.should eq ""
            section.api_key.should eq "null"
          end
        end

        it "reads Bool and Float fields the way the built-in pass does" do
          vars = {"AMBER_SPEC_OVERRIDE_ENABLED" => "1", "AMBER_SPEC_OVERRIDE_INTERVAL_SECONDS" => "2"}
          with_env(vars) do
            config = app_config_with_custom_section("spec_override")
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override, SpecOverrideConfig)
            section.enabled?.should be_true
            section.interval_seconds.should eq 2.0
          end
        end

        it "raises a ConfigurationError naming the variable for a Float field that is not a number" do
          with_env({"AMBER_SPEC_OVERRIDE_INTERVAL_SECONDS" => "agentc-placeholder:not-a-number"}) do
            config = app_config_with_custom_section("spec_override")
            error = expect_raises(Amber::Exceptions::ConfigurationError, /AMBER_SPEC_OVERRIDE_INTERVAL_SECONDS/) do
              EnvOverride.apply_all(config)
            end
            error.message.should eq "AMBER_SPEC_OVERRIDE_INTERVAL_SECONDS: value is not a number"
            error.message.to_s.should_not contain "not-a-number"
          end
        end

        it "creates a nested section that is nil to hold its override" do
          with_env({"AMBER_SPEC_OVERRIDE_RELAY_HOST" => "relay.example.com"}) do
            config = app_config_with_custom_section("spec_override")
            config.custom(:spec_override, SpecOverrideConfig).relay.should be_nil
            EnvOverride.apply_all(config)
            relay = config.custom(:spec_override, SpecOverrideConfig).relay
            relay.should_not be_nil
            if relay
              relay.host.should eq "relay.example.com"
              relay.port.should eq 25
            end
          end
        end

        it "leaves a nil nested section nil when none of its variables is set" do
          with_env({"AMBER_SPEC_OVERRIDE_TIMEOUT" => "15"}) do
            config = app_config_with_custom_section("spec_override")
            EnvOverride.apply_all(config)
            config.custom(:spec_override, SpecOverrideConfig).relay.should be_nil
          end
        end

        it "keeps a field the type does not serialize when another field is overridden" do
          Amber::Configuration.register_custom("spec_override_sourced", SpecOverrideConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_SOURCED_TIMEOUT" => "75"}) do
            settings = Amber::Environment::Loader.new(:v2_with_custom_section, "./spec/support/config/").settings
            section = settings.custom(:spec_override_sourced, SpecOverrideConfig)
            section.timeout.should eq 75
            section.api_key.should eq "agentc-placeholder:spec-yaml-key"
            section.signing_secret.should eq "agentc-placeholder:spec-yaml-signing-secret"
          end
        end

        it "keeps a registered default's unserialized field when another field is overridden" do
          registered_default = SpecOverrideConfig.new
          registered_default.signing_secret = "agentc-placeholder:spec-registered-signing-secret"
          registered_default.api_key = "agentc-placeholder:spec-registered-key"
          Amber::Configuration.register_custom("spec_override_registered", registered_default)
          with_env({"AMBER_SPEC_OVERRIDE_REGISTERED_TIMEOUT" => "20"}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override_registered, SpecOverrideConfig)
            section.timeout.should eq 20
            section.api_key.should eq "agentc-placeholder:spec-registered-key"
            section.signing_secret.should eq "agentc-placeholder:spec-registered-signing-secret"
          end
        end

        it "raises a ConfigurationError, not the converter's error that quotes the value" do
          Amber::Configuration.register_custom("spec_override_converted", SpecOverrideConvertedConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_CONVERTED_API_TOKEN" => "agentc-placeholder:rejected-override"}) do
            config = AppConfig.new
            error = expect_raises(Amber::Exceptions::ConfigurationError, /AMBER_SPEC_OVERRIDE_CONVERTED_API_TOKEN/) do
              EnvOverride.apply_all(config)
            end
            error.message.should eq "AMBER_SPEC_OVERRIDE_CONVERTED_API_TOKEN: value does not fit the field type in the spec_override_converted section"
            error.message.to_s.should_not contain "rejected-override"
            error.cause.should be_nil
          end
        end

        it "registers a type whose converters cannot write, leaving those fields out of the default" do
          Amber::Configuration.register_custom("spec_override_read_only", SpecOverrideReadOnlyFieldsConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_READ_ONLY_TIMEOUT" => "9"}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override_read_only, SpecOverrideReadOnlyFieldsConfig)
            section.timeout.should eq 9
            section.label.should eq "declared-label"
            section.hint.should eq "declared-hint"
          end
        end

        it "raises a ConfigurationError, not the default writer's error that quotes the value" do
          Amber::Configuration.register_custom("spec_override_quoting_default", SpecOverrideQuotingDefaultConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_QUOTING_DEFAULT_TIMEOUT" => "3"}) do
            config = AppConfig.new
            error = expect_raises(Amber::Exceptions::ConfigurationError, /quoting_default/) do
              EnvOverride.apply_all(config)
            end
            error.message.should eq "The registered default of the spec_override_quoting_default section could not be written as YAML"
            error.message.to_s.should_not contain "spec-quoted-default"
            error.cause.should be_nil
          end
        end

        it "overrides the keys a Hash field already has and adds none" do
          Amber::Configuration.register_custom("spec_override_hash", SpecOverrideHashConfig.new)
          vars = {"AMBER_SPEC_OVERRIDE_HASH_LABELS_TEAM" => "ops", "AMBER_SPEC_OVERRIDE_HASH_LABELS_EXTRA" => "ignored"}
          with_env(vars) do
            config = AppConfig.new
            config.custom_configs["spec_override_hash"] = "labels:\n  team: core\n"
            EnvOverride.apply_all(config)
            config.custom(:spec_override_hash, SpecOverrideHashConfig).labels.should eq({"team" => "ops"})
          end
        end

        it "overrides Hash(String, String?) keys when the custom section is absent from YAML" do
          Amber::Configuration.register_custom("spec_override_nullable_hash", SpecOverrideNullableHashConfig.new)
          vars = {
            "AMBER_SPEC_OVERRIDE_NULLABLE_HASH_URLS_PRIMARY" => "https://new.example",
            "AMBER_SPEC_OVERRIDE_NULLABLE_HASH_URLS_EXTRA"   => "https://ignored.example",
          }
          with_env(vars) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override_nullable_hash, SpecOverrideNullableHashConfig)
            section.urls.should eq({"primary" => "https://new.example", "backup" => nil})
            section.tags.should eq(["alpha", nil])
          end
        end

        it "fills a nil entry in a registered Hash(String, String?) default when absent from YAML" do
          Amber::Configuration.register_custom("spec_override_nullable_hash_fill", SpecOverrideNullableHashConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_NULLABLE_HASH_FILL_URLS_BACKUP" => "https://backup.example"}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override_nullable_hash_fill, SpecOverrideNullableHashConfig)
            section.urls.should eq({"primary" => "https://old.example", "backup" => "https://backup.example"})
          end
        end

        it "replaces a malformed mapping in a String field with the field's variable" do
          Amber::Configuration.register_custom("spec_override_malformed", SpecOverrideConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_MALFORMED_API_KEY" => "agentc-placeholder:spec-replaced-key"}) do
            config = AppConfig.new
            config.custom_configs["spec_override_malformed"] = "api_key:\n  stray: value\n"
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override_malformed, SpecOverrideConfig)
            section.api_key.should eq "agentc-placeholder:spec-replaced-key"
          end
        end

        it "leaves a section alone when a variable shares its prefix but names no field" do
          Amber::Configuration.register_custom("spec_override_quoting_unused", SpecOverrideQuotingDefaultConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_QUOTING_UNUSED_NOT_A_FIELD" => "1"}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            config.custom_configs.has_key?("spec_override_quoting_unused").should be_false
          end
        end

        it "leaves a section alone when a Hash key variable names no key and the default cannot be written" do
          Amber::Configuration.register_custom("spec_override_quoting_hash", SpecOverrideQuotingHashConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_QUOTING_HASH_LABELS_UNKNOWN" => "1"}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            config.custom_configs.has_key?("spec_override_quoting_hash").should be_false
          end
        end

        it "converts a Hash key's variable like a field of the Hash's value type" do
          Amber::Configuration.register_custom("spec_override_rates", SpecOverrideRatesConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_RATES_RATES_USD" => "2"}) do
            config = AppConfig.new
            config.custom_configs["spec_override_rates"] = "rates:\n  usd: 1.5\n"
            EnvOverride.apply_all(config)
            config.custom(:spec_override_rates, SpecOverrideRatesConfig).rates.should eq({"usd" => 2.0})
          end
        end

        it "keeps a nil the registered default holds when another field is overridden" do
          default_instance = SpecOverrideNilDefaultConfig.new
          default_instance.region = nil
          Amber::Configuration.register_custom("spec_override_nil_default", default_instance)
          with_env({"AMBER_SPEC_OVERRIDE_NIL_DEFAULT_TIMEOUT" => "7"}) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override_nil_default, SpecOverrideNilDefaultConfig)
            section.timeout.should eq 7
            section.region.should be_nil
          end
        end

        it "registers a section type nested inside itself and overrides its first level" do
          Amber::Configuration.register_custom("spec_override_tree", SpecOverrideTreeConfig.new)
          vars = {"AMBER_SPEC_OVERRIDE_TREE_LABEL" => "trunk", "AMBER_SPEC_OVERRIDE_TREE_CHILD_LABEL" => "leaf"}
          with_env(vars) do
            config = AppConfig.new
            EnvOverride.apply_all(config)
            section = config.custom(:spec_override_tree, SpecOverrideTreeConfig)
            section.label.should eq "trunk"
            section.child.should be_nil
          end
        end

        it "reaches a section loaded from YAML by the loader" do
          Amber::Configuration.register_custom("spec_override_loaded", SpecOverrideConfig.new)
          with_env({"AMBER_SPEC_OVERRIDE_LOADED_API_KEY" => "agentc-placeholder:spec-loader-env-key"}) do
            settings = Amber::Environment::Loader.new(:v2_minimal, "./spec/support/config/").settings
            settings.custom(:spec_override_loaded, SpecOverrideConfig).api_key.should eq "agentc-placeholder:spec-loader-env-key"
          end
        end
      end

      it "applies multiple overrides at once" do
        vars = {
          "AMBER_SERVER_HOST"    => "0.0.0.0",
          "AMBER_SERVER_PORT"    => "8080",
          "AMBER_DATABASE_URL"   => "postgres://prod/db",
          "AMBER_JOBS_WORKERS"   => "16",
          "AMBER_MAILER_ADAPTER" => "smtp",
        }
        with_env(vars) do
          config = AppConfig.new
          EnvOverride.apply_all(config)
          config.server.host.should eq "0.0.0.0"
          config.server.port.should eq 8080
          config.database.url.should eq "postgres://prod/db"
          config.jobs.workers.should eq 16
          config.mailer.adapter.should eq "smtp"
        end
      end

      it "overrides server.request_slots from AMBER_SERVER_REQUEST_SLOTS_* variables" do
        with_env({
          "AMBER_SERVER_REQUEST_SLOTS_ENABLED"               => "true",
          "AMBER_SERVER_REQUEST_SLOTS_COUNT"                 => "16384",
          "AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE"       => "4096",
          "AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS" => "0.25",
        }) do
          request_slots = EnvOverride.apply_all(AppConfig.new).server.request_slots
          request_slots.enabled?.should be_true
          request_slots.count.should eq 16_384
          request_slots.buffer_bytesize.should eq 4_096
          request_slots.trim_interval.should eq 250.milliseconds
        end
      end

      context "at the boundary: AMBER_SERVER_REQUEST_SLOTS_ENABLED and _POISON_ON_RELEASE at \"1\"" do
        it "turns both on" do
          with_env({
            "AMBER_SERVER_REQUEST_SLOTS_ENABLED"           => "1",
            "AMBER_SERVER_REQUEST_SLOTS_POISON_ON_RELEASE" => "1",
          }) do
            request_slots = EnvOverride.apply_all(AppConfig.new).server.request_slots
            request_slots.enabled?.should be_true
            request_slots.poison_on_release?.should be_true
          end
        end
      end

      context "just past the boundary: AMBER_SERVER_REQUEST_SLOTS_ENABLED and _POISON_ON_RELEASE at \"2\"" do
        it "turns both off, over a YAML value of true" do
          with_env({
            "AMBER_SERVER_REQUEST_SLOTS_ENABLED"           => "2",
            "AMBER_SERVER_REQUEST_SLOTS_POISON_ON_RELEASE" => "2",
          }) do
            config = AppConfig.new
            config.server.request_slots.enabled = true
            config.server.request_slots.poison_on_release = true
            request_slots = EnvOverride.apply_all(config).server.request_slots
            request_slots.enabled?.should be_false
            request_slots.poison_on_release?.should be_false
          end
        end
      end

      describe "a numeric variable whose value is not a number of the setting's type (#2152)" do
        # Every numeric variable the built-in pass reads, by the type it parses.
        list_of_int32_variables = %w(
          AMBER_SERVER_PROCESS_COUNT
          AMBER_SERVER_GC_INITIAL_HEAP_MIB
          AMBER_SERVER_GC_FREE_SPACE_DIVISOR
          AMBER_SERVER_GC_MAX_HEAP_MIB
          AMBER_SERVER_GC_PAUSE_TARGET_MS
          AMBER_SERVER_KEEP_ALIVE_TIMEOUT_SECONDS
          AMBER_SERVER_KEEP_ALIVE_TIMEOUT_UNDER_PRESSURE_SECONDS
          AMBER_SERVER_REQUEST_HEAD_TIMEOUT_SECONDS
          AMBER_SERVER_REQUEST_BODY_TIMEOUT_SECONDS
          AMBER_SERVER_WRITE_TIMEOUT_SECONDS
          AMBER_SERVER_SSL_SESSION_TICKET_COUNT
          AMBER_SERVER_HTTP2_MAX_CONCURRENT_STREAMS
          AMBER_SERVER_HTTP2_MAX_STREAMS_PER_CONNECTION
          AMBER_SERVER_HTTP2_HEADER_TABLE_SIZE
          AMBER_SESSION_EXPIRES
          AMBER_SESSION_MAX_AGE_SECONDS
          AMBER_SESSION_MAX_MEMORY_SESSIONS
          AMBER_JOBS_WORKERS
          AMBER_MAILER_SMTP_PORT
          AMBER_PARAMS_MAX_ARRAY_INDEX
          AMBER_PARAMS_MAX_ARRAY_INDEX_GAP
          AMBER_PARAMS_MAX_ARRAY_PADDING
          AMBER_PARAMS_MAX_PARAMS
          AMBER_PARAMS_MAX_NESTING_DEPTH
          AMBER_PARAMS_MAX_KEY_BYTES
          AMBER_PARAMS_MAX_VALUE_BYTES
          AMBER_PARAMS_MAX_FORM_BODY_BYTES
          AMBER_PARAMS_MAX_PART_HEADER_BYTES
          AMBER_PARAMS_MAX_WEBSOCKET_MESSAGE_BYTES
          AMBER_PARAMS_MAX_DOCUMENT_BODY_BYTES
        )
        list_of_int64_variables = %w(
          AMBER_PARAMS_MAX_MULTIPART_BODY_BYTES
          AMBER_PARAMS_MAX_MULTIPART_RESTORE_BYTES
          AMBER_PARAMS_MAX_FILE_BYTES
        )
        list_of_float_variables = %w(
          AMBER_SERVER_HTTP2_PREFACE_TIMEOUT_SECONDS
          AMBER_SERVER_HTTP2_IDLE_TIMEOUT_SECONDS
          AMBER_SERVER_HTTP2_HEADER_TIMEOUT_SECONDS
          AMBER_SERVER_HTTP2_PING_TIMEOUT_SECONDS
          AMBER_SERVER_HTTP2_DRAIN_TIMEOUT_SECONDS
          AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS
          AMBER_JOBS_POLLING_INTERVAL_SECONDS
          AMBER_JOBS_SCHEDULER_INTERVAL_SECONDS
        )

        list_of_int32_variables.each do |variable|
          it "refuses #{variable}=abc with a ConfigurationError naming the variable" do
            with_env({variable => "abc"}) do
              error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
              error.message.should eq %(#{variable} must be a whole number between -2147483648 and 2147483647, got "abc")
            end
          end
        end

        list_of_int64_variables.each do |variable|
          it "refuses #{variable}=abc with a ConfigurationError naming the variable" do
            with_env({variable => "abc"}) do
              error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
              error.message.should eq %(#{variable} must be a whole number between -9223372036854775808 and 9223372036854775807, got "abc")
            end
          end
        end

        list_of_float_variables.each do |variable|
          it "refuses #{variable}=abc with a ConfigurationError naming the variable" do
            with_env({variable => "abc"}) do
              error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
              error.message.should eq %(#{variable} must be a finite number, got "abc")
            end
          end
        end

        describe "an Int32 setting (AMBER_SERVER_GC_INITIAL_HEAP_MIB)" do
          {"-2147483648" => Int32::MIN, "2147483647" => Int32::MAX}.each do |written, mib|
            context "at the boundary: #{written}" do
              it "sets server.gc_initial_heap_mib" do
                with_env({"AMBER_SERVER_GC_INITIAL_HEAP_MIB" => written}) do
                  EnvOverride.apply_all(AppConfig.new).server.gc_initial_heap_mib.should eq mib
                end
              end
            end
          end

          {"-2147483649", "2147483648", "", "12.5", "0x10"}.each do |written|
            context "just past the boundary, or not a whole number: #{written.inspect}" do
              it "raises with the whole message" do
                with_env({"AMBER_SERVER_GC_INITIAL_HEAP_MIB" => written}) do
                  error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                  error.message.should eq "AMBER_SERVER_GC_INITIAL_HEAP_MIB must be a whole number between -2147483648 and 2147483647, got #{written.inspect}"
                end
              end
            end
          end
        end

        describe "an Int64 setting (AMBER_PARAMS_MAX_FILE_BYTES)" do
          {"-9223372036854775808", "9223372036854775807"}.each do |written|
            context "at the boundary: #{written}" do
              it "reads the number and refuses it with the range of params.max_file_bytes" do
                with_env({"AMBER_PARAMS_MAX_FILE_BYTES" => written}) do
                  error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                  error.message.should eq "Configuration errors:\n  - params.max_file_bytes must be between 1 and 1073741824, got #{written}"
                end
              end
            end
          end

          {"-9223372036854775809", "9223372036854775808", ""}.each do |written|
            context "just past the boundary, or not a whole number: #{written.inspect}" do
              it "raises with the whole message" do
                with_env({"AMBER_PARAMS_MAX_FILE_BYTES" => written}) do
                  error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                  error.message.should eq "AMBER_PARAMS_MAX_FILE_BYTES must be a whole number between -9223372036854775808 and 9223372036854775807, got #{written.inspect}"
                end
              end
            end
          end
        end

        describe "the part header limit (AMBER_PARAMS_MAX_PART_HEADER_BYTES)" do
          it "keeps the configured limit when the variable is absent" do
            with_env({"AMBER_PARAMS_MAX_PART_HEADER_BYTES" => nil}) do
              config = AppConfig.new
              config.params.max_part_header_bytes = 8_192
              EnvOverride.apply_all(config).params.max_part_header_bytes.should eq 8_192
            end
          end

          it "sets only params.max_part_header_bytes" do
            # Every other setting, with whatever else the environment overrides.
            expected = with_env({"AMBER_PARAMS_MAX_PART_HEADER_BYTES" => nil}) { EnvOverride.apply_all(AppConfig.new) }
            expected.params.max_part_header_bytes = 4_096

            with_env({"AMBER_PARAMS_MAX_PART_HEADER_BYTES" => "4096"}) do
              config = AppConfig.new
              config.params.max_part_header_bytes = 8_192
              overridden = EnvOverride.apply_all(config)
              overridden.params.max_part_header_bytes.should eq 4_096
              overridden.to_yaml.should eq expected.to_yaml
            end
          end

          it "leaves the previous value in the environment, also after a refusal" do
            with_env({"AMBER_PARAMS_MAX_PART_HEADER_BYTES" => "2048"}) do
              with_env({"AMBER_PARAMS_MAX_PART_HEADER_BYTES" => "4096"}) do
                EnvOverride.apply_all(AppConfig.new).params.max_part_header_bytes.should eq 4_096
              end
              EnvOverride.apply_all(AppConfig.new).params.max_part_header_bytes.should eq 2_048

              error = expect_raises(Amber::Exceptions::ConfigurationError) do
                with_env({"AMBER_PARAMS_MAX_PART_HEADER_BYTES" => "abc"}) { EnvOverride.apply_all(AppConfig.new) }
              end
              error.message.should eq %(AMBER_PARAMS_MAX_PART_HEADER_BYTES must be a whole number between -2147483648 and 2147483647, got "abc")
              EnvOverride.apply_all(AppConfig.new).params.max_part_header_bytes.should eq 2_048
            end
          end

          {"1" => 1, "1048576" => 1_048_576}.each do |written, bytes|
            context "at the boundary: #{written}" do
              it "sets a limit that validation accepts" do
                with_env({"AMBER_PARAMS_MAX_PART_HEADER_BYTES" => written}) do
                  params = EnvOverride.apply_all(AppConfig.new).params
                  params.max_part_header_bytes.should eq bytes
                  params.validate!
                end
              end
            end
          end

          {"0", "1048577"}.each do |written|
            context "just past the boundary: #{written}" do
              it "raises with the whole message" do
                with_env({"AMBER_PARAMS_MAX_PART_HEADER_BYTES" => written}) do
                  error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                  error.list_of_errors.should eq ["params.max_part_header_bytes must be between 1 and 1048576, got #{written}"]
                end
              end
            end
          end
        end

        describe "a Float64 setting (AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS)" do
          {"-1.7976931348623157e308" => -Float64::MAX, "1.7976931348623157e308" => Float64::MAX}.each do |written, seconds|
            context "at the boundary: #{written}" do
              it "sets server.request_slots.trim_interval_seconds" do
                with_env({"AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS" => written}) do
                  EnvOverride.apply_all(AppConfig.new).server.request_slots.trim_interval_seconds.should eq seconds
                end
              end
            end
          end

          {"1.8e308", "-1.8e308", "inf", "nan", ""}.each do |written|
            context "just past the boundary, or not a finite number: #{written.inspect}" do
              it "raises with the whole message" do
                with_env({"AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS" => written}) do
                  error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                  error.message.should eq "AMBER_SERVER_REQUEST_SLOTS_TRIM_INTERVAL_SECONDS must be a finite number, got #{written.inspect}"
                end
              end
            end
          end
        end

        describe "settings with their own range" do
          {
            "AMBER_JOBS_MAX_RETAINED_JOBS"               => "1 and 10000",
            "AMBER_SERVER_MAX_CONNECTIONS"               => "0 and 2147483647",
            "AMBER_SERVER_PORT"                          => "1 and 65535",
            "AMBER_SERVER_LISTEN_BACKLOG"                => "1 and 65535",
            "AMBER_SERVER_REQUEST_SLOTS_COUNT"           => "1 and 16384",
            "AMBER_SERVER_REQUEST_SLOTS_BUFFER_BYTESIZE" => "4096 and 1048576",
          }.each do |variable, range|
            {"abc", "9223372036854775808", ""}.each do |written|
              it "refuses #{variable}=#{written.inspect} naming the variable and the setting's range" do
                with_env({variable => written}) do
                  error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                  error.message.should eq "#{variable} must be a whole number between #{range}, got #{written.inspect}"
                end
              end
            end
          end

          {"1" => 1_u16, "10000" => 10_000_u16}.each do |written, count|
            context "at the boundary: AMBER_JOBS_MAX_RETAINED_JOBS=#{written}" do
              it "sets jobs.max_retained_jobs" do
                with_env({"AMBER_JOBS_MAX_RETAINED_JOBS" => written}) do
                  EnvOverride.apply_all(AppConfig.new).jobs.max_retained_jobs.should eq count
                end
              end
            end
          end

          {"0", "10001", "9223372036854775807"}.each do |written|
            context "just past the boundary, or the largest Int64: AMBER_JOBS_MAX_RETAINED_JOBS=#{written}" do
              it "raises the setting's own range message" do
                with_env({"AMBER_JOBS_MAX_RETAINED_JOBS" => written}) do
                  error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_all(AppConfig.new) }
                  error.message.should eq "jobs.max_retained_jobs must be between 1 and 10000, got #{written}"
                end
              end
            end
          end
        end
      end
    end

    describe ".apply_params" do
      it "sets params.max_params from AMBER_PARAMS_MAX_PARAMS" do
        with_env({"AMBER_PARAMS_MAX_PARAMS" => "500"}) do
          config = ParamsConfig.new
          EnvOverride.apply_params(config)
          config.max_params.should eq 500
        end
      end

      context "at the boundary: AMBER_PARAMS_MAX_PARAMS=2147483647 and AMBER_PARAMS_MAX_MULTIPART_BODY_BYTES=9223372036854775807" do
        it "reads both numbers, lists both ranges and keeps both limits" do
          with_env({"AMBER_PARAMS_MAX_PARAMS" => "2147483647", "AMBER_PARAMS_MAX_MULTIPART_BODY_BYTES" => "9223372036854775807"}) do
            config = ParamsConfig.new
            error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_params(config) }
            error.list_of_errors.should eq [
              "params.max_params must be between 1 and 1000000, got 2147483647",
              "params.max_multipart_body_bytes must be between 1 and 68719476736, got 9223372036854775807",
            ]
            config.max_params.should eq 1_000
            config.max_multipart_body_bytes.should eq 134_217_728
          end
        end
      end

      context "just past the boundary: AMBER_PARAMS_MAX_PARAMS=2147483648" do
        it "raises ConfigurationError naming the variable" do
          with_env({"AMBER_PARAMS_MAX_PARAMS" => "2147483648"}) do
            error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_params(ParamsConfig.new) }
            error.message.should eq %(AMBER_PARAMS_MAX_PARAMS must be a whole number between -2147483648 and 2147483647, got "2147483648")
          end
        end
      end

      context "just past the boundary: AMBER_PARAMS_MAX_MULTIPART_BODY_BYTES=9223372036854775808" do
        it "raises ConfigurationError naming the variable" do
          with_env({"AMBER_PARAMS_MAX_MULTIPART_BODY_BYTES" => "9223372036854775808"}) do
            error = expect_raises(Amber::Exceptions::ConfigurationError) { EnvOverride.apply_params(ParamsConfig.new) }
            error.message.should eq %(AMBER_PARAMS_MAX_MULTIPART_BODY_BYTES must be a whole number between -9223372036854775808 and 9223372036854775807, got "9223372036854775808")
          end
        end
      end
    end
  end
end
