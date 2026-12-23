require "../../spec_helper"

# Each section's `validate!` checks every setting and reports every refusal in
# one `ConfigurationError`; a single refusal keeps its own message (#2150,
# docs/decisions/0060-validation-reports-every-refused-setting.md). The
# boundary is the number of refusals: one keeps its message, two are listed.
module Amber::Configuration
  describe Amber::Exceptions::ConfigurationError do
    describe ".raise_collected" do
      it "raises nothing for no refusals" do
        Amber::Exceptions::ConfigurationError.raise_collected([] of Amber::Exceptions::ConfigurationError).should be_nil
      end

      context "at the boundary: one refusal" do
        it "raises that refusal as it is" do
          refusal = Amber::Exceptions::ConfigurationError.new("first refusal")
          error = expect_raises(Amber::Exceptions::ConfigurationError) do
            Amber::Exceptions::ConfigurationError.raise_collected([refusal])
          end
          error.should be(refusal)
          error.message.should eq "first refusal"
        end
      end

      context "just past the boundary: two refusals" do
        it "raises one error listing every message in order" do
          list_of_refusals = [
            Amber::Exceptions::ConfigurationError.new("first refusal"),
            Amber::Exceptions::ConfigurationError.new(["second refusal", "third refusal"]),
          ]
          error = expect_raises(Amber::Exceptions::ConfigurationError) do
            Amber::Exceptions::ConfigurationError.raise_collected(list_of_refusals)
          end
          error.list_of_errors.should eq ["first refusal", "second refusal", "third refusal"]
          error.message.should eq "Configuration errors:\n  - first refusal\n  - second refusal\n  - third refusal"
        end
      end
    end

    describe ".collect" do
      it "adds nothing when the block raises nothing" do
        list_of_refusals = [] of Amber::Exceptions::ConfigurationError
        Amber::Exceptions::ConfigurationError.collect(list_of_refusals) { }
        list_of_refusals.should be_empty
      end

      context "at the boundary: the block raises a ConfigurationError" do
        it "adds that refusal and raises nothing" do
          list_of_refusals = [] of Amber::Exceptions::ConfigurationError
          Amber::Exceptions::ConfigurationError.collect(list_of_refusals) do
            raise Amber::Exceptions::ConfigurationError.new("collected")
          end
          list_of_refusals.map(&.message).should eq ["collected"]
        end
      end

      context "just past the boundary: the block raises any other error" do
        it "lets it through and adds nothing" do
          list_of_refusals = [] of Amber::Exceptions::ConfigurationError
          expect_raises(ArgumentError, "not a refusal") do
            Amber::Exceptions::ConfigurationError.collect(list_of_refusals) { raise ArgumentError.new("not a refusal") }
          end
          list_of_refusals.should be_empty
        end
      end
    end
  end

  describe ServerConfig do
    describe "#validate!" do
      it "accepts the default settings" do
        ServerConfig.new.validate!.should be_nil
      end

      context "at the boundary: one refused setting" do
        it "keeps its own message" do
          config = ServerConfig.new
          config.port = 0
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "server.port must be between 1 and 65535, got 0"
          error.list_of_errors.should eq ["server.port must be between 1 and 65535, got 0"]
        end

        it "keeps the list message of a section that lists its own refusals" do
          config = ServerConfig.new
          config.request_slots.count = 0
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n  - server.request_slots.count must be between 1 and 16384, got 0"
        end
      end

      context "just past the boundary: two refused settings" do
        it "reports a short secret_key_base next to a bad port" do
          config = ServerConfig.new
          config.port = 0
          config.secret_key_base = "short" # secret-scan-gate:allow
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - server.port must be between 1 and 65535, got 0\n" \
                                  "  - server.secret_key_base must be at least 32 bytes, got 5"
        end

        it "reports both missing TLS files" do
          config = ServerConfig.new
          config.ssl.key_file = "/nonexistent/amber-2150/key.pem"
          config.ssl.cert_file = "/nonexistent/amber-2150/cert.pem"
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - server.ssl.key_file does not exist: /nonexistent/amber-2150/key.pem\n" \
                                  "  - server.ssl.cert_file does not exist: /nonexistent/amber-2150/cert.pem"
        end

        it "reports refusals from the connection, TLS, HTTP/2, production and UNIX socket checks together" do
          config = ServerConfig.new
          config.port = 65_536
          config.gc_free_space_divisor = -1
          config.ssl.session_ticket_count = 17
          config.process_count = 0
          config.http2.max_concurrent_streams = 0
          config.unix_socket = "/nonexistent/amber-2150/app.sock"
          expect_refusal_in_production(config, "Configuration errors:\n" \
                                               "  - server.port must be between 1 and 65535, got 65536\n" \
                                               "  - server.gc_free_space_divisor must be 0 or more, got -1\n" \
                                               "  - server.ssl.session_ticket_count must be between 0 and 16, got 17\n" \
                                               "  - server.process_count must be at least 1, got 0\n" \
                                               "  - server.secret_key_base must be set in production\n" \
                                               "  - server.http2.max_concurrent_streams must be between 1 and 1000000, got 0")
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
      end

      describe "a UNIX socket with process_count (#2181)" do
        it "passes with process_count 1" do
          config = ServerConfig.new
          config.unix_socket = "/nonexistent/amber-2181/app.sock"
          config.process_count = 1
          config.validate!.should be_nil
        end

        context "at the boundary: process_count 0 with a UNIX socket" do
          it "raises the process_count refusal once, not the UNIX-socket one too" do
            config = ServerConfig.new
            config.unix_socket = "/nonexistent/amber-2181/app.sock"
            config.process_count = 0
            error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
            error.message.should eq "server.process_count must be at least 1, got 0"
          end
        end

        context "just past the boundary: process_count 2 with a UNIX socket" do
          it "raises the UNIX-socket refusal" do
            config = ServerConfig.new
            config.unix_socket = "/nonexistent/amber-2181/app.sock"
            config.process_count = 2
            error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
            error.message.should eq "server.unix_socket requires server.process_count 1, got 2"
          end
        end

        it "still refuses process_count 0 when ServerConfig.check_unix_socket! is called on its own" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.check_unix_socket!(false, 0) }
          error.message.should eq "server.unix_socket requires server.process_count 1, got 0"
        end
      end
    end

    describe "#check_connection_settings!" do
      it "accepts the default settings" do
        ServerConfig.new.check_connection_settings!.should be_nil
      end

      context "at the boundary: one refused setting" do
        it "keeps its own message" do
          config = ServerConfig.new
          config.listen_backlog = 0
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.check_connection_settings! }
          error.message.should eq "server.listen_backlog must be between 1 and 65535, got 0"
        end
      end

      context "just past the boundary: two refused settings" do
        it "reports both" do
          config = ServerConfig.new
          config.gc_max_heap_mib = -1
          config.write_timeout_seconds = -1
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.check_connection_settings! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - server.gc_max_heap_mib must be 0 or more, got -1\n" \
                                  "  - server.write_timeout_seconds must be 0 (none) or more, got -1"
        end

        it "reports a port set in code next to a listen_backlog of 0, the port first" do
          config = ServerConfig.new
          config.port = 0
          config.listen_backlog = 0
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.check_connection_settings! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - server.port must be between 1 and 65535, got 0\n" \
                                  "  - server.listen_backlog must be between 1 and 65535, got 0"
        end
      end
    end

    describe ".check_unix_socket!" do
      it "accepts one process without TLS" do
        ServerConfig.check_unix_socket!(false, 1).should be_nil
      end

      context "at the boundary: one refusal" do
        it "keeps its own message" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.check_unix_socket!(false, 2) }
          error.message.should eq "server.unix_socket requires server.process_count 1, got 2"
        end
      end

      context "just past the boundary: TLS and two processes" do
        it "reports both" do
          error = expect_raises(Amber::Exceptions::ConfigurationError) { ServerConfig.check_unix_socket!(true, 2) }
          error.message.should eq "Configuration errors:\n" \
                                  "  - server.unix_socket cannot be combined with server.ssl; terminate TLS at the proxy\n" \
                                  "  - server.unix_socket requires server.process_count 1, got 2"
        end
      end
    end
  end

  describe SSLConfig do
    describe "#validate!" do
      it "accepts the default settings" do
        SSLConfig.new.validate!.should be_nil
      end

      context "at the boundary: one refused setting" do
        it "keeps its own message" do
          config = SSLConfig.new
          config.session_ticket_count = 17
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "server.ssl.session_ticket_count must be between 0 and 16, got 17"
        end
      end

      context "just past the boundary: an empty list, an unknown name and a ticket count" do
        it "reports all three" do
          config = SSLConfig.new
          config.list_of_cipher_suites = [] of String
          config.list_of_key_exchange_groups = ["x25519", "ffdhe2048"]
          config.session_ticket_count = -1
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - server.ssl.cipher_suites must name at least one of TLS_AES_128_GCM_SHA256, TLS_CHACHA20_POLY1305_SHA256, TLS_AES_256_GCM_SHA384\n" \
                                  "  - server.ssl.key_exchange_groups entry \"ffdhe2048\" is not one of X25519MLKEM768, x25519, secp256r1\n" \
                                  "  - server.ssl.session_ticket_count must be between 0 and 16, got -1"
        end
      end
    end
  end

  describe SessionConfig do
    describe "#validate!" do
      it "accepts the default settings" do
        SessionConfig.new.validate!.should be_nil
      end

      context "at the boundary: one refused setting" do
        it "keeps its own message" do
          config = SessionConfig.new
          config.max_memory_sessions = 0
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "session.max_memory_sessions must be at least 1, got 0"
        end
      end

      context "just past the boundary: every setting refused" do
        it "reports all four" do
          config = SessionConfig.new
          config.store = "invalid_store"
          config.expires = 34_560_001
          config.max_age_seconds = 0
          config.max_memory_sessions = 0
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - session.store must be one of signed_cookie, encrypted_cookie, adapter, redis, got 'invalid_store'\n" \
                                  "  - session.expires must be between 0 and 34560000 seconds, got 34560001\n" \
                                  "  - session.max_age_seconds must be between 1 and 34560000 seconds, got 0\n" \
                                  "  - session.max_memory_sessions must be at least 1, got 0"
        end
      end
    end
  end

  describe JobsConfig do
    describe "#validate!" do
      it "accepts the default settings" do
        JobsConfig.new.validate!.should be_nil
      end

      context "at the boundary: one refused setting" do
        it "keeps its own message" do
          config = JobsConfig.from_yaml("workers: 0\n")
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "jobs.workers must be at least 1, got 0"
        end
      end

      context "just past the boundary: the workers and both intervals refused" do
        it "reports all three" do
          config = JobsConfig.from_yaml("workers: 0\npolling_interval_seconds: 0\nscheduler_interval_seconds: -1\n")
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - jobs.workers must be at least 1, got 0\n" \
                                  "  - jobs.polling_interval_seconds must be a positive number of seconds, got 0.0\n" \
                                  "  - jobs.scheduler_interval_seconds must be a positive number of seconds, got -1.0"
        end
      end
    end
  end

  describe MailerConfig do
    describe "#validate!" do
      it "accepts the default settings" do
        MailerConfig.new.validate!.should be_nil
      end

      context "at the boundary: one refused setting" do
        it "keeps its own message" do
          config = MailerConfig.new
          config.adapter = "smtp"
          config.smtp.host = "smtp.example.com"
          config.smtp.port = 65_536
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "mailer.smtp.port must be between 1 and 65535, got 65536"
        end
      end

      context "just past the boundary: a missing host and a bad port" do
        it "reports both" do
          config = MailerConfig.new
          config.adapter = "smtp"
          config.smtp.host = ""
          config.smtp.port = 0
          error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
          error.message.should eq "Configuration errors:\n" \
                                  "  - mailer.smtp.host must be set when mailer adapter is 'smtp'\n" \
                                  "  - mailer.smtp.port must be between 1 and 65535, got 0"
        end
      end
    end
  end
end
