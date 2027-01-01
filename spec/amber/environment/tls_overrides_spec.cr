require "../../spec_helper"
require "../../support/tls_file_pairs"

private module TLSFallbackApp
  include Amber::Environment
end

# Distinct file and environment values expose both a reversed priority and
# one variable accidentally supplying its neighbor.
private LIST_OF_TLS_INPUTS = [
  {"key_file", "k", "env.key"},
  {"cert_file", "c", "env.crt"},
  {"cipher_suites", "[TLS_CHACHA20_POLY1305_SHA256]", "TLS_AES_256_GCM_SHA384, TLS_AES_128_GCM_SHA256"},
  {"key_exchange_groups", "[x25519]", "secp256r1, X25519MLKEM768"},
  {"session_ticket_count", "0", "16"},
]

private def with_tls_loader(& : Amber::Environment::Loader, String ->) : Nil
  list_of_variables = LIST_OF_TLS_INPUTS.map { |field, _, _| "AMBER_SERVER_SSL_#{field.upcase}" }
  list_of_variables << "AMBER_SERVER_PORT" << "AMBER_ENV"
  previous = list_of_variables.to_h { |variable| {variable, ENV[variable]?} }
  directory = File.tempname("amber-tls-settings")
  Dir.mkdir_p(directory)
  path = File.join(directory, "development.yml")
  begin
    list_of_variables.each { |variable| ENV[variable] = nil }
    File.write(path, "port: 3000\n")
    yield Amber::Environment::Loader.new("development", directory), path
  ensure
    previous.each { |variable, value| ENV[variable] = value }
    File.delete?(path)
    Dir.delete(directory)
  end
end

# A flat file carries just the two paths. The other three top-level keys
# stay application data even when spelled with the same ssl_ prefix.
private def tls_yaml(nested : Bool, file : Array(Bool)) : String
  list_of_fields = [] of String
  LIST_OF_TLS_INPUTS.zip(file) do |(field, value, _), present|
    list_of_fields << "#{nested ? "" : "ssl_"}#{field}: #{value}" if present
  end
  if nested
    "server:\n  port: 3000\n  ssl: {#{list_of_fields.join(", ")}}\n"
  else
    "port: 3000\n#{list_of_fields.join('\n')}\n"
  end
end

describe Amber::Environment::Loader do
  describe "#settings" do
    it "uses each TLS variable independently in both formats, then the file, then the default" do
      with_tls_loader do |loader, path|
        {true, false}.each do |nested|
          [false, true].each_repeated_permutation(LIST_OF_TLS_INPUTS.size) do |file|
            File.write(path, tls_yaml(nested, file))
            key = file[0] ? "k" : nil
            cert = file[1] ? "c" : nil
            suites = nested && file[2] ? ["TLS_CHACHA20_POLY1305_SHA256"] : Amber::Configuration::SSLConfig::DEFAULT_CIPHER_SUITES
            groups = nested && file[3] ? ["x25519"] : Amber::Configuration::SSLConfig::DEFAULT_KEY_EXCHANGE_GROUPS
            tickets = nested && file[4] ? 0_u8 : 1_u8

            [false, true].each_repeated_permutation(LIST_OF_TLS_INPUTS.size) do |env|
              LIST_OF_TLS_INPUTS.zip(env) do |(field, _, value), present|
                ENV["AMBER_SERVER_SSL_#{field.upcase}"] = present ? value : nil
              end
              settings = loader.settings
              rule = "each TLS variable overrides only its own field (nested #{nested}, file #{file}, environment #{env})"
              paths = {env[0] ? "env.key" : key, env[1] ? "env.crt" : cert}
              {settings.ssl_key_file, settings.ssl_cert_file}.should eq(paths), rule
              ssl = settings.server.ssl
              {ssl.key_file, ssl.cert_file}.should eq(paths), rule
              ssl.list_of_cipher_suites.should eq(env[2] ? ["TLS_AES_256_GCM_SHA384", "TLS_AES_128_GCM_SHA256"] : suites), rule
              ssl.list_of_key_exchange_groups.should eq(env[3] ? ["secp256r1", "X25519MLKEM768"] : groups), rule
              ssl.session_ticket_count.should eq(env[4] ? 16_u8 : tickets), rule
            end
          end
        end
      end
    end

    it "keeps all five TLS overrides after a switch fails without a settings file" do
      with_tls_loader do |_, path|
        File.delete(path)
        TLSFallbackApp.path = File.dirname(path)
        LIST_OF_TLS_INPUTS.each { |field, _, value| ENV["AMBER_SERVER_SSL_#{field.upcase}"] = value }
        TLSFallbackApp.env = :test
        loaded = TLSFallbackApp.settings
        ssl = loaded.server.ssl
        {ssl.key_file, ssl.cert_file}.should eq({"env.key", "env.crt"})
        ssl.list_of_cipher_suites.should eq(["TLS_AES_256_GCM_SHA384", "TLS_AES_128_GCM_SHA256"])
        ssl.list_of_key_exchange_groups.should eq(["secp256r1", "X25519MLKEM768"])
        ssl.session_ticket_count.should eq(16)

        directory = File.expand_path(File.dirname(path))
        error = expect_raises(Amber::Exceptions::EnvironmentFileMissing) { TLSFallbackApp.env = :production }
        error.message.should eq("Environment file missing for production: Amber looked for #{directory}/production.yml " \
                                "and #{directory}/.production.enc. Outside development and test Amber does not start on default settings; " \
                                "add one of these files, or set AMBER_ROOT to the application's root directory.")
        TLSFallbackApp.settings.should be(loaded)
        ENV["AMBER_SERVER_SSL_SESSION_TICKET_COUNT"] = "bad"
        error = expect_raises(Amber::Exceptions::ConfigurationError) { TLSFallbackApp.env = :development }
        error.message.should eq("AMBER_SERVER_SSL_SESSION_TICKET_COUNT must be a whole number between -2147483648 and 2147483647, got \"bad\"")
        TLSFallbackApp.settings.should be(loaded)
        TLSFallbackApp.env.to_s.should eq("test")
      end
    end

    context "at the boundary: one-character paths, one or more names, zero to sixteen tickets" do
      it "keeps load-time TLS choices while other flat settings can still change" do
        with_tls_loader do |loader, _|
          ENV["AMBER_SERVER_SSL_KEY_FILE"] = "k"
          ENV["AMBER_SERVER_SSL_CERT_FILE"] = "c"
          ENV["AMBER_SERVER_SSL_CIPHER_SUITES"] = "TLS_AES_128_GCM_SHA256"
          ENV["AMBER_SERVER_SSL_KEY_EXCHANGE_GROUPS"] = "secp256r1, x25519, X25519MLKEM768"
          ENV["AMBER_SERVER_SSL_SESSION_TICKET_COUNT"] = "0"
          settings = loader.settings
          settings.server_terminates_tls?.should be_true

          ENV["AMBER_SERVER_SSL_SESSION_TICKET_COUNT"] = "16"
          settings.ssl_cert_file = nil
          settings.ssl_key_file = "x"
          settings.server_terminates_tls?.should be_false
          settings.database_url = "after-load"
          settings.database.url.should eq("after-load")
          ssl = settings.server.ssl
          {ssl.key_file, ssl.cert_file}.should eq({"x", nil})
          settings.ssl_cert_file = "y"
          ssl.validate!
          ssl.session_ticket_count.should eq(0)
          ssl.list_of_cipher_suites.should eq(["TLS_AES_128_GCM_SHA256"])
          ssl.list_of_key_exchange_groups.should eq(["secp256r1", "x25519", "X25519MLKEM768"])
          reloaded = loader.settings.server.ssl
          reloaded.validate!
          reloaded.session_ticket_count.should eq(16)
          ssl.session_ticket_count.should eq(0)
          settings.ssl_cert_file = "new.crt"
          ssl.cert_file.should eq("new.crt")
          ssl.key_file = "new.key"
          settings.ssl_key_file.should eq("new.key")
        end
      end
    end

    it "keeps the flat port and applies the nested port override alongside TLS" do
      with_tls_loader do |loader, path|
        ENV["AMBER_SERVER_SSL_KEY_FILE"] = "k"
        ENV["AMBER_SERVER_SSL_CERT_FILE"] = "c"
        {"port: 3000\n" => 3000_u16, "server:\n  port: 3000\n" => 4000_u16}.each do |content, port|
          File.write(path, content)
          ENV["AMBER_SERVER_PORT"] = nil
          loader.settings.port.should eq(3000)
          ENV["AMBER_SERVER_PORT"] = "4000"
          settings = loader.settings
          settings.port.should eq(port)
          settings.server_terminates_tls?.should be_true
        end
      end
    end

    it "keeps loading all five overrides under 128 KiB and reading the scheme under 8 bytes" do
      with_tls_loader do |loader, _|
        LIST_OF_TLS_INPUTS.each { |field, _, value| ENV["AMBER_SERVER_SSL_#{field.upcase}"] = value }
        settings = loader.settings
        settings.server_terminates_tls?.should be_true
        expect_allocation_under(131_072_u64, "flat TLS settings load", calls: 32) { loader.settings }
        expect_allocation_under(8_u64, "flat TLS scheme") { settings.server_terminates_tls? }
      end
    end

    context "just past the boundary: a missing or blank path" do
      it "refuses a blank override even when the flat file names both paths" do
        with_tls_loader do |loader, path|
          File.write(path, "ssl_key_file: k\nssl_cert_file: c\n")
          ENV["AMBER_SERVER_SSL_CERT_FILE"] = ""
          error = expect_raises(Amber::Exceptions::ConfigurationError) { loader.settings.server.ssl.validate! }
          error.message.should eq("server.ssl.cert_file is empty; #{TLSFilePairs::HOW_TO_REPAIR}")
        end
      end

      TLSFilePairs.each("k", "c") do |name, key, cert|
        next if TLSFilePairs.expected_refusals(name).empty?
        it "reports every incomplete path for #{name}" do
          with_tls_loader do |loader, _|
            ENV["AMBER_SERVER_SSL_KEY_FILE"] = key
            ENV["AMBER_SERVER_SSL_CERT_FILE"] = cert
            error = expect_raises(Amber::Exceptions::ConfigurationError) { loader.settings.server.ssl.validate! }
            error.message.should eq(TLSFilePairs.expected_outcome(name, "https").lchop("Amber::Exceptions::ConfigurationError: "))
          end
        end
      end
    end

    context "just past the boundary: a refused preference" do
      {
        "CIPHER_SUITES"       => "TLS_AES_128_GCM_SHA256, TLS_CHACHA20_POLY1305_SHA256, TLS_AES_256_GCM_SHA384",
        "KEY_EXCHANGE_GROUPS" => "X25519MLKEM768, x25519, secp256r1",
      }.each do |field, supported|
        {"" => "must name at least one of", " , " => "must name at least one of", "bad" => "entry \"bad\" is not one of"}.each do |value, refusal|
          it "names #{field} for #{value.inspect}" do
            with_tls_loader do |loader, _|
              ENV["AMBER_SERVER_SSL_#{field}"] = value
              error = expect_raises(Amber::Exceptions::ConfigurationError) { loader.settings.server.ssl.validate! }
              error.message.should eq("server.ssl.#{field.downcase} #{refusal} #{supported}")
            end
          end
        end
      end

      {"-2147483648", "-1", "17", "2147483647"}.each do |value|
        it "refuses #{value} tickets at validation" do
          with_tls_loader do |loader, _|
            ENV["AMBER_SERVER_SSL_SESSION_TICKET_COUNT"] = value
            ssl = loader.settings.server.ssl
            error = expect_raises(Amber::Exceptions::ConfigurationError) { ssl.validate! }
            error.message.should eq("server.ssl.session_ticket_count must be between 0 and 16, got #{value}")
          end
        end
      end

      {"", "1.5", "-2147483649", "2147483648", "9223372036854775808"}.each do |value|
        it "refuses #{value.inspect} tickets at load time" do
          with_tls_loader do |loader, _|
            ENV["AMBER_SERVER_SSL_SESSION_TICKET_COUNT"] = value
            error = expect_raises(Amber::Exceptions::ConfigurationError) { loader.settings }
            error.message.should eq("AMBER_SERVER_SSL_SESSION_TICKET_COUNT must be a whole number between -2147483648 and 2147483647, got #{value.inspect}")
          end
        end
      end
    end
  end
end
