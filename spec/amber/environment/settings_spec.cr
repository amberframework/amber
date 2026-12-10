require "../../spec_helper"

module Amber::Environment
  describe Settings do
    Dir.cd CURRENT_DIR

    it "loads default environment settings from yaml file" do
      test_yaml = File.read(File.expand_path("./spec/support/config/test.yml"))
      settings = Amber::Settings.from_yaml(test_yaml)

      settings.logging.severity.should eq Log::Severity::Warn
      settings.logging.colorize.should eq true
      settings.database_url.should eq "mysql://root@localhost:3306/test_settings_test"
      settings.host.should eq "0.0.0.0"
      settings.name.should eq "test_settings"
      settings.port.should eq 3000
      settings.port_reuse.should eq true
      settings.process_count.should eq 1
      settings.secret_key_base.should_not be_nil
      settings.secrets.should eq({"description" => "Store your test secrets credentials and settings here."})
      settings.secrets.is_a?(Hash(String, String)?).should be_true
      settings.session.should eq({
        :key => "amber.session", :store => :signed_cookie, :expires => 0, :adapter => "memory",
        :max_age_seconds => 1_209_600,
      })
      settings.ssl_key_file.should be_nil
      settings.ssl_cert_file.should be_nil
    end

    it "loads logging color setting from yaml file" do
      color_yaml = File.read(File.expand_path("./spec/support/config/test_with_color.yml"))
      settings = Amber::Settings.from_yaml(color_yaml)
      settings.logging.color.should eq :red
    end

    describe "#static_file_server" do
      it "sets default headers value as empty map" do
        test_yaml = File.read(File.expand_path("./spec/support/config/development.yml"))
        settings = Amber::Settings.from_yaml(test_yaml)
        settings.pipes.dig?("static", "headers").should eq({} of String => Amber::Settings::SettingValue)
      end

      it "sets header file settings from environment yaml file" do
        test_yaml = File.read(File.expand_path("./spec/support/config/with_static_pipe_settings.yml"))
        settings = Amber::Settings.from_yaml(test_yaml)
        settings.pipes.dig?("static", "headers").should eq({"Cache-Control" => "private, max-age=7200"})
      end
    end

    describe "#logging_v2" do
      it "preserves logging.colorize: false from V1 YAML" do
        settings = Amber::Settings.from_yaml("name: app\nlogging:\n  colorize: false\n")
        settings.logging_v2.colorize.should be_false
      end

      context "at the boundary: explicit true or omitted colorize key" do
        it "keeps colorize true when explicitly true or absent" do
          explicit_true = Amber::Settings.from_yaml("name: app\nlogging:\n  colorize: true\n")
          explicit_true.logging_v2.colorize.should be_true

          omitted = Amber::Settings.from_yaml("name: app\nlogging:\n  severity: info\n")
          omitted.logging_v2.colorize.should be_true
        end
      end

      context "just past the boundary: non-boolean colorize value in logging_config" do
        it "falls back to true and leaves logging_v2.colorize enabled rather than false" do
          settings = Amber::Settings.new
          settings.logging_config = {"colorize" => "yes"} of String => String | Bool | Array(String)
          settings.logging_v2.colorize.should_not be_false
          settings.logging_v2.colorize.should be_true
        end
      end
    end

    describe "#to_app_config" do
      it "builds a V2 AppConfig from V1 flat settings including logging.colorize: false" do
        settings = Amber::Settings.from_yaml("name: app\nport: 4100\nlogging:\n  colorize: false\n")
        app_config = settings.to_app_config
        app_config.name.should eq "app"
        app_config.server.port.should eq 4100
        app_config.logging.colorize.should be_false
      end

      context "at the boundary: default V1 Settings" do
        it "materializes valid defaults and returns the same cached instance" do
          settings = Amber::Settings.new
          app_config = settings.to_app_config
          app_config.logging.colorize.should be_true
          settings.to_app_config.should be(app_config)
        end
      end

      context "just past the boundary: invalid V1 port propagated to AppConfig" do
        it "fails validation on the resulting AppConfig" do
          settings = Amber::Settings.from_yaml("name: app\nport: 0\n")
          expect_raises(Amber::Exceptions::ConfigurationError, /server\.port/) do
            settings.to_app_config.server.validate!
          end
        end
      end
    end

    describe "synchronizing flat server properties with settings.server" do
      describe "#host" do
        it "reads updates made via settings.server.host" do
          settings = Amber::Settings.new
          settings.server.host = "0.0.0.0"
          settings.host.should eq "0.0.0.0"
        end

        context "at the boundary: before to_app_config is built" do
          it "returns the V1 host without materializing AppConfig" do
            settings = Amber::Settings.from_yaml("name: app\nhost: 127.0.0.2\n")
            settings.host.should eq "127.0.0.2"
          end
        end

        context "just past the boundary: replaced via app_config=" do
          it "stops returning the stale V1 host once AppConfig is assigned" do
            settings = Amber::Settings.new
            settings.app_config = Amber::Configuration::AppConfig.from_yaml("server:\n  host: 10.0.0.5\n")
            settings.host.should_not eq "localhost"
            settings.host.should eq "10.0.0.5"
          end
        end
      end

      describe "#host=" do
        it "updates settings.server.host when AppConfig is already present" do
          settings = Amber::Settings.new
          settings.server.host = "0.0.0.0"
          settings.host = "127.0.0.1"
          settings.server.host.should eq "127.0.0.1"
        end

        context "at the boundary: assigned before to_app_config is built" do
          it "propagates when server is later accessed" do
            settings = Amber::Settings.new
            settings.host = "192.168.1.10"
            settings.server.host.should eq "192.168.1.10"
          end
        end

        context "just past the boundary: subsequent server.host mutation" do
          it "no longer returns the old flat host value" do
            settings = Amber::Settings.new
            settings.host = "192.168.1.10"
            settings.server.host = "10.1.2.3"
            settings.host.should_not eq "192.168.1.10"
            settings.host.should eq "10.1.2.3"
          end
        end
      end

      describe "#port" do
        it "reads updates made via settings.server.port" do
          settings = Amber::Settings.new
          settings.server.port = 8080
          settings.port.should eq 8080
        end

        context "at the boundary: port 1 and 65535 through settings.server.port" do
          it "reads both boundary port values" do
            settings = Amber::Settings.new
            [1, 65_535].each do |boundary_port|
              settings.server.port = boundary_port
              settings.port.should eq boundary_port
            end
          end
        end

        context "just past the boundary: invalid port 0 assigned on settings.server.port" do
          it "surfaces 0 on settings.port and fails server.validate!" do
            settings = Amber::Settings.new
            settings.server.port = 0
            settings.port.should eq 0
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.port/) do
              settings.server.validate!
            end
          end
        end
      end

      describe "#port=" do
        it "updates settings.server.port when AppConfig is already present" do
          settings = Amber::Settings.new
          settings.server.port = 8080
          settings.port = 9090
          settings.server.port.should eq 9090
        end

        context "at the boundary: assigned before to_app_config is built" do
          it "propagates without losing later V1 logging_config edits" do
            settings = Amber::Settings.new
            settings.port = 4567
            settings.logging_config = {"colorize" => false} of String => String | Bool | Array(String)
            settings.server.port.should eq 4567
            settings.logging_v2.colorize.should be_false
          end
        end

        context "just past the boundary: invalid port set via port= after server initialized" do
          it "propagates to server.port and fails server.validate!" do
            settings = Amber::Settings.new
            settings.server.port = 3000
            settings.port = 70_000
            settings.server.port.should eq 70_000
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.port/) do
              settings.server.validate!
            end
          end
        end
      end

      describe "#port_reuse" do
        it "reads false assigned via settings.server.port_reuse" do
          settings = Amber::Settings.new
          settings.server.port_reuse = false
          settings.port_reuse.should be_false
        end

        context "at the boundary: toggling false and true on settings.server.port_reuse" do
          it "tracks both boolean states" do
            settings = Amber::Settings.new
            settings.server.port_reuse = false
            settings.port_reuse.should be_false
            settings.server.port_reuse = true
            settings.port_reuse.should be_true
          end
        end

        context "just past the boundary: replaced via app_config= with port_reuse false" do
          it "reads false from the assigned AppConfig" do
            settings = Amber::Settings.new
            settings.app_config = Amber::Configuration::AppConfig.from_yaml("server:\n  port_reuse: false\n")
            settings.port_reuse.should be_false
          end
        end
      end

      describe "#port_reuse=" do
        it "updates settings.server.port_reuse when AppConfig is already present" do
          settings = Amber::Settings.new
          settings.server.port_reuse = true
          settings.port_reuse = false
          settings.server.port_reuse.should be_false
        end

        context "at the boundary: assigned false before to_app_config is built" do
          it "propagates false to server.port_reuse" do
            settings = Amber::Settings.new
            settings.port_reuse = false
            settings.server.port_reuse.should be_false
          end
        end

        context "just past the boundary: overwritten back to true via server.port_reuse" do
          it "no longer returns false on settings.port_reuse" do
            settings = Amber::Settings.new
            settings.port_reuse = false
            settings.server.port_reuse = true
            settings.port_reuse.should_not be_false
          end
        end
      end

      describe "#process_count" do
        it "reads updates made via settings.server.process_count" do
          settings = Amber::Settings.new
          settings.server.process_count = 4
          settings.process_count.should eq 4
        end

        context "at the boundary: process_count 1 with unix_socket" do
          it "reads 1 on settings.process_count" do
            settings = Amber::Settings.new
            settings.server.unix_socket = "/tmp/amber-sync-spec.sock"
            settings.server.process_count = 1
            settings.process_count.should eq 1
          end
        end

        context "just past the boundary: process_count 0 on settings.server.process_count" do
          it "surfaces 0 on settings.process_count and fails server.validate!" do
            settings = Amber::Settings.new
            settings.server.process_count = 0
            settings.process_count.should eq 0
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.process_count/) do
              settings.server.validate!
            end
          end
        end
      end

      describe "#process_count=" do
        it "updates settings.server.process_count when AppConfig is already present" do
          settings = Amber::Settings.new
          settings.server.process_count = 4
          settings.process_count = 2
          settings.server.process_count.should eq 2
        end

        context "at the boundary: assigned before to_app_config is built" do
          it "propagates to server.process_count" do
            settings = Amber::Settings.new
            settings.process_count = 3
            settings.server.process_count.should eq 3
          end
        end

        context "just past the boundary: process_count 0 set via process_count= after server initialized" do
          it "propagates to server.process_count and fails server.validate!" do
            settings = Amber::Settings.new
            settings.server.process_count = 2
            settings.process_count = 0
            settings.server.process_count.should eq 0
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.process_count/) do
              settings.server.validate!
            end
          end
        end
      end

      describe "#secret_key_base" do
        it "reads updates made via settings.server.secret_key_base" do
          settings = Amber::Settings.new
          secret = "s" * 40
          settings.server.secret_key_base = secret
          settings.secret_key_base.should eq secret
        end

        context "at the boundary: 32-character secret through settings.server" do
          it "reads the exact 32-character secret" do
            settings = Amber::Settings.new
            secret = "k" * 32
            settings.server.secret_key_base = secret
            settings.secret_key_base.should eq secret
          end
        end

        context "just past the boundary: short secret through settings.server" do
          it "surfaces on secret_key_base and fails server.validate!" do
            settings = Amber::Settings.new
            settings.server.secret_key_base = "agentc-placeholder:short"
            settings.secret_key_base.should eq "agentc-placeholder:short"
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.secret_key_base/) do
              settings.server.validate!
            end
          end
        end
      end

      describe "#secret_key_base=" do
        it "updates settings.server.secret_key_base when AppConfig is already present" do
          settings = Amber::Settings.new
          settings.server.secret_key_base = "a" * 32
          updated = "b" * 32
          settings.secret_key_base = updated
          settings.server.secret_key_base.should eq updated
        end

        context "at the boundary: assigned before to_app_config is built" do
          it "propagates to server.secret_key_base" do
            settings = Amber::Settings.new
            secret = "c" * 32
            settings.secret_key_base = secret
            settings.server.secret_key_base.should eq secret
          end
        end

        context "just past the boundary: short secret set via secret_key_base= after server initialized" do
          it "propagates to server.secret_key_base and fails server.validate!" do
            settings = Amber::Settings.new
            settings.server.secret_key_base = "a" * 32
            settings.secret_key_base = "agentc-placeholder:tiny"
            settings.server.secret_key_base.should eq "agentc-placeholder:tiny"
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.secret_key_base/) do
              settings.server.validate!
            end
          end
        end
      end

      describe "#ssl_key_file" do
        it "reads updates made via settings.server.ssl.key_file" do
          settings = Amber::Settings.new
          settings.server.ssl.key_file = "/tmp/server.key"
          settings.ssl_key_file.should eq "/tmp/server.key"
        end

        context "at the boundary: clearing server.ssl.key_file back to nil" do
          it "returns nil on settings.ssl_key_file" do
            settings = Amber::Settings.new
            settings.ssl_key_file = "/tmp/server.key"
            settings.server.ssl.key_file = nil
            settings.ssl_key_file.should be_nil
          end
        end

        context "just past the boundary: paired with server.ssl.cert_file and unix_socket" do
          it "fails check_unix_socket! because server_terminates_tls? is true" do
            settings = Amber::Settings.new
            settings.server.ssl.key_file = "/tmp/server.key"
            settings.server.ssl.cert_file = "/tmp/server.crt"
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.ssl/) do
              Amber::Configuration::ServerConfig.check_unix_socket!(settings.server_terminates_tls?, settings.process_count)
            end
          end
        end
      end

      describe "#ssl_key_file=" do
        it "updates settings.server.ssl.key_file when AppConfig is already present" do
          settings = Amber::Settings.new
          settings.server.ssl.key_file = "/tmp/old.key"
          settings.ssl_key_file = "/tmp/new.key"
          settings.server.ssl.key_file.should eq "/tmp/new.key"
        end

        context "at the boundary: resetting ssl_key_file to nil after setting it" do
          it "clears settings.server.ssl.key_file to nil" do
            settings = Amber::Settings.new
            settings.server.ssl.key_file = "/tmp/old.key"
            settings.ssl_key_file = nil
            settings.server.ssl.key_file.should be_nil
          end
        end

        context "just past the boundary: missing key file path set via ssl_key_file= with cert_file" do
          it "propagates to server.ssl.key_file and fails server.validate!" do
            settings = Amber::Settings.new
            settings.server.ssl.cert_file = __FILE__
            settings.ssl_key_file = "/nonexistent/amber-spec-missing.key"
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.ssl\.key_file/) do
              settings.server.validate!
            end
          end
        end
      end

      describe "#ssl_cert_file" do
        it "reads updates made via settings.server.ssl.cert_file" do
          settings = Amber::Settings.new
          settings.server.ssl.cert_file = "/tmp/server.crt"
          settings.ssl_cert_file.should eq "/tmp/server.crt"
        end

        context "at the boundary: clearing server.ssl.cert_file back to nil" do
          it "returns nil on settings.ssl_cert_file" do
            settings = Amber::Settings.new
            settings.ssl_cert_file = "/tmp/server.crt"
            settings.server.ssl.cert_file = nil
            settings.ssl_cert_file.should be_nil
          end
        end

        context "just past the boundary: replaced via app_config= with missing cert_file and key_file" do
          it "surfaces cert_file from AppConfig and fails server.validate!" do
            settings = Amber::Settings.new
            settings.app_config = Amber::Configuration::AppConfig.from_yaml("server:\n  ssl:\n    key_file: #{__FILE__}\n    cert_file: /nonexistent/amber-spec-app.crt\n")
            settings.ssl_cert_file.should eq "/nonexistent/amber-spec-app.crt"
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.ssl\.cert_file/) do
              settings.server.validate!
            end
          end
        end
      end

      describe "#ssl_cert_file=" do
        it "updates settings.server.ssl.cert_file when AppConfig is already present" do
          settings = Amber::Settings.new
          settings.server.ssl.cert_file = "/tmp/old.crt"
          settings.ssl_cert_file = "/tmp/new.crt"
          settings.server.ssl.cert_file.should eq "/tmp/new.crt"
        end

        context "at the boundary: resetting ssl_cert_file to nil after setting it" do
          it "clears settings.server.ssl.cert_file to nil" do
            settings = Amber::Settings.new
            settings.server.ssl.cert_file = "/tmp/old.crt"
            settings.ssl_cert_file = nil
            settings.server.ssl.cert_file.should be_nil
          end
        end

        context "just past the boundary: missing cert file path set via ssl_cert_file= with key_file" do
          it "propagates to server.ssl.cert_file and fails server.validate!" do
            settings = Amber::Settings.new
            settings.server.ssl.key_file = __FILE__
            settings.ssl_cert_file = "/nonexistent/amber-spec-missing.crt"
            expect_raises(Amber::Exceptions::ConfigurationError, /server\.ssl\.cert_file/) do
              settings.server.validate!
            end
          end
        end
      end
    end
  end
end
