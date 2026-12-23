require "../../spec_helper"
require "log/spec"

# Secrets and keys shorter than the cipher needs, and session lifetimes
# outside their range, are refused at startup with a message naming the
# setting.
private MINIMUM = Amber::Environment::Settings::MINIMUM_SECRET_BYTESIZE

# Runs the block with *previous_secrets* and *secret_key_base* in
# `Amber.settings`, then restores both.
private def with_secrets(previous_secrets : Array(String), secret_key_base : String = "k" * 64, &)
  earlier_previous_secrets = Amber.settings.previous_secrets
  earlier_secret = Amber.settings.secret_key_base
  Amber.settings.previous_secrets = previous_secrets
  Amber.settings.secret_key_base = secret_key_base
  yield
ensure
  Amber.settings.previous_secrets = earlier_previous_secrets if earlier_previous_secrets
  Amber.settings.secret_key_base = earlier_secret if earlier_secret
end

private def with_session_lifetime(max_age_seconds : Int32, expires : Int32 = 0, &)
  earlier_session_config = Amber.settings.session_config
  Amber.settings.session = {
    "key" => "spec.session", "store" => "signed_cookie", "expires" => expires,
    "adapter" => "memory", "max_age_seconds" => max_age_seconds,
  }
  yield
ensure
  Amber.settings.session = earlier_session_config if earlier_session_config
end

private def with_encryption_key(key : String, &)
  earlier_key = ENV[Amber::Support::ENCRYPT_ENV]?
  ENV[Amber::Support::ENCRYPT_ENV] = key
  yield
ensure
  ENV[Amber::Support::ENCRYPT_ENV] = earlier_key
end

describe "secret and session settings" do
  describe "previous_secrets" do
    context "at the boundary: an entry of MINIMUM_SECRET_BYTESIZE bytes" do
      it "is accepted" do
        with_secrets(["p" * MINIMUM]) { Amber.settings.check_session_and_secrets! }
      end
    end

    context "just past the boundary: an entry of MINIMUM_SECRET_BYTESIZE - 1 bytes" do
      it "is refused, naming the entry" do
        with_secrets(["p" * MINIMUM, "p" * (MINIMUM - 1)]) do
          expect_raises(Amber::Exceptions::ConfigurationError, "previous_secrets[1] must be at least 32 bytes, got 31") do
            Amber.settings.check_session_and_secrets!
          end
        end
      end
    end

    it "refuses a blank entry" do
      with_secrets([""]) do
        expect_raises(Amber::Exceptions::ConfigurationError, "previous_secrets[0] must be at least 32 bytes, got 0") do
          Amber.settings.check_session_and_secrets!
        end
      end
    end
  end

  describe "server.secret_key_base" do
    context "at the boundary: MINIMUM_SECRET_BYTESIZE bytes in 16 two-byte characters" do
      it "is accepted at startup and by validate!" do
        with_secrets([] of String, secret_key_base: "é" * (MINIMUM // 2)) { Amber.settings.check_session_and_secrets! }
        config = Amber::Configuration::ServerConfig.new
        config.secret_key_base = "é" * (MINIMUM // 2)
        config.validate!
      end
    end

    context "just past the boundary: MINIMUM_SECRET_BYTESIZE - 1 bytes" do
      it "is refused at startup" do
        with_secrets([] of String, secret_key_base: "s" * (MINIMUM - 1)) do
          expect_raises(Amber::Exceptions::ConfigurationError, "server.secret_key_base must be at least 32 bytes, got 31") do
            Amber::Server.instance.check_listener_settings!
          end
        end
      end

      it "is refused by validate!" do
        config = Amber::Configuration::ServerConfig.new
        config.secret_key_base = "s" * (MINIMUM - 1)
        expect_raises(Amber::Exceptions::ConfigurationError, "server.secret_key_base must be at least 32 bytes, got 31") do
          config.validate!
        end
      end
    end
  end

  describe "AMBER_ENCRYPTION_KEY" do
    minimum = Amber::Support::FileEncryptor::MINIMUM_KEY_BYTESIZE

    context "at the boundary: a key of MINIMUM_KEY_BYTESIZE bytes" do
      it "is accepted" do
        with_encryption_key("e" * minimum) do
          Amber::Support::FileEncryptor.encryption_key.should eq("e" * minimum)
        end
      end
    end

    context "just past the boundary: a key of MINIMUM_KEY_BYTESIZE - 1 bytes" do
      it "is refused, naming the variable" do
        with_encryption_key("e" * (minimum - 1)) do
          expect_raises(Amber::Exceptions::ConfigurationError, "AMBER_ENCRYPTION_KEY must hold an encryption key of at least 32 bytes, got 31") do
            Amber::Support::FileEncryptor.encryption_key
          end
        end
      end
    end

    it "names the key file when the key came from it" do
      key_path = File.tempname("amber-short-key-file")
      earlier_key = ENV[Amber::Support::ENCRYPT_ENV]?
      begin
        File.write(key_path, "short\n")
        ENV.delete(Amber::Support::ENCRYPT_ENV)
        expect_raises(Amber::Exceptions::ConfigurationError, "#{key_path} must hold an encryption key of at least 32 bytes, got 5") do
          Amber::Support::FileEncryptor.encryption_key(key_path)
        end
      ensure
        ENV[Amber::Support::ENCRYPT_ENV] = earlier_key
        File.delete?(key_path)
      end
    end
  end

  describe Amber::Configuration::SessionConfig do
    max = Amber::Configuration::SessionConfig::MAX_LIFETIME_SECONDS

    it "defaults session.max_age_seconds to two weeks" do
      Amber::Configuration::SessionConfig.new.max_age_seconds.should eq(1_209_600)
    end

    context "at the boundary: session.max_age_seconds of 1" do
      it "is accepted" do
        config = Amber::Configuration::SessionConfig.new
        config.max_age_seconds = 1
        config.validate!
      end
    end

    context "just past the boundary: session.max_age_seconds of 0" do
      it "is refused" do
        config = Amber::Configuration::SessionConfig.new
        config.max_age_seconds = 0
        expect_raises(Amber::Exceptions::ConfigurationError, "session.max_age_seconds must be between 1 and 34560000 seconds, got 0") do
          config.validate!
        end
      end
    end

    context "at the boundary: session.max_age_seconds of MAX_LIFETIME_SECONDS" do
      it "is accepted" do
        config = Amber::Configuration::SessionConfig.new
        config.max_age_seconds = max
        config.validate!
      end
    end

    context "just past the boundary: session.max_age_seconds of MAX_LIFETIME_SECONDS + 1" do
      it "is refused" do
        config = Amber::Configuration::SessionConfig.new
        config.max_age_seconds = max + 1
        expect_raises(Amber::Exceptions::ConfigurationError, "session.max_age_seconds must be between 1 and 34560000 seconds, got 34560001") do
          config.validate!
        end
      end
    end

    context "at the boundary: session.expires of 0 and of MAX_LIFETIME_SECONDS" do
      it "is accepted" do
        config = Amber::Configuration::SessionConfig.new
        config.expires = 0
        config.validate!
        config.expires = max
        config.validate!
      end
    end

    context "just past the boundary: session.expires of MAX_LIFETIME_SECONDS + 1" do
      it "is refused" do
        config = Amber::Configuration::SessionConfig.new
        config.expires = max + 1
        expect_raises(Amber::Exceptions::ConfigurationError, "session.expires must be between 0 and 34560000 seconds, got 34560001") do
          config.validate!
        end
      end
    end

    context "just past the boundary: session.max_age_seconds of 0 in the settings" do
      it "is refused when the server starts" do
        with_session_lifetime(0) do
          expect_raises(Amber::Exceptions::ConfigurationError, "session.max_age_seconds must be between 1 and 34560000 seconds, got 0") do
            Amber::Server.instance.check_listener_settings!
          end
        end
      end
    end

    it "reads AMBER_SESSION_MAX_AGE_SECONDS" do
      earlier = ENV["AMBER_SESSION_MAX_AGE_SECONDS"]?
      ENV["AMBER_SESSION_MAX_AGE_SECONDS"] = "600"
      begin
        config = Amber::Configuration::AppConfig.new
        Amber::Configuration::EnvOverride.apply_all(config)
        config.session.max_age_seconds.should eq(600)
      ensure
        ENV["AMBER_SESSION_MAX_AGE_SECONDS"] = earlier
      end
    end
  end
end

# Runs the block with *process_count* processes and sessions in *store*
# with *adapter*, then restores both.
private def with_processes_and_sessions(process_count : Int32, store : String, adapter : String, &)
  earlier_process_count = Amber.settings.process_count
  earlier_session_config = Amber.settings.session_config
  Amber.settings.process_count = process_count
  Amber.settings.session = {"key" => "spec.session", "store" => store, "expires" => 0, "adapter" => adapter}
  yield
ensure
  Amber.settings.process_count = earlier_process_count if earlier_process_count
  Amber.settings.session = earlier_session_config if earlier_session_config
end

describe "the per-process sign-out warning" do
  it "is logged once for 2 processes, a cookie store and the memory adapter" do
    {"signed_cookie", "encrypted_cookie"}.each do |store|
      with_processes_and_sessions(2, store, "memory") do
        Log.capture("amber.server", :warn) do |logs|
          Amber::Server.warn_about_per_process_sign_outs
          logs.check(:warn, "This app runs 2 processes with cookie sessions and session.adapter memory, so a sign-out revokes the session only in the process that handled it; set session.adapter to a shared adapter such as Redis.")
          logs.empty
        end
      end
    end
  end

  it "is not logged for 1 process, a shared adapter, or the adapter store" do
    [{1, "signed_cookie", "memory"}, {2, "signed_cookie", "redis"}, {2, "adapter", "memory"}].each do |process_count, store, adapter|
      with_processes_and_sessions(process_count, store, adapter) do
        Log.capture("amber.server", :warn) do |logs|
          Amber::Server.warn_about_per_process_sign_outs
          logs.empty
        end
      end
    end
  end
end
