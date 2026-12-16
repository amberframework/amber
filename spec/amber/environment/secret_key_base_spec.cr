require "../../spec_helper"

# An app whose settings file does not exist.
private module AppWithoutASettingsFile
  include Amber::Environment

  # Loads its settings as a test-environment app with no settings file.
  # The environment is pinned because other specs leave `AMBER_ENV` set to
  # names (such as "production") that refuse a missing file (#2128).
  def self.load_settings : Amber::Environment::Settings
    @@settings = nil
    @@env = Amber::Environment::Env.new("test")
    self.path = "./no_such_settings_directory/"
    settings
  end
end

# Runs the block with `AMBER_SERVER_SECRET_KEY_BASE` set to *secret*, or unset.
private def with_secret_variable(secret : String?, &) : Nil
  earlier_secret = ENV["AMBER_SERVER_SECRET_KEY_BASE"]?
  ENV["AMBER_SERVER_SECRET_KEY_BASE"] = secret
  begin
    yield
  ensure
    ENV["AMBER_SERVER_SECRET_KEY_BASE"] = earlier_secret
  end
end

# Loads *content* as the settings file of *environment*.
private def load_settings(content : String, environment : String = "development") : Amber::Environment::Settings
  directory = File.tempname("amber-secret-key-base")
  settings_file = File.join(directory, "#{environment}.yml")
  Dir.mkdir_p(directory)
  begin
    File.write(settings_file, content)
    Amber::Environment::Loader.new(environment, directory).settings
  ensure
    File.delete?(settings_file)
    Dir.delete?(directory)
  end
end

describe Amber::Environment::Settings do
  describe "#secret_key_base" do
    list_of_files_without_a_secret = {
      "an empty file"              => "",
      "a comment-only file"        => "# comment only\n",
      "a flat file with no secret" => "name: app\n",
      "a flat file, blank secret"  => "secret_key_base: ' '\n",
      "a V2 file with no secret"   => "server:\n  port: 3000\n",
      "a V2 file, empty secret"    => "server:\n  secret_key_base: ''\n",
      "a V2 file, blank secret"    => "server:\n  secret_key_base: ' '\n",
    }

    list_of_files_without_a_secret.each do |description, content|
      context "with #{description}" do
        it "is random in development and production" do
          with_secret_variable(nil) do
            ["development", "production"].each do |environment|
              settings = load_settings(content, environment)
              settings.has_a_configured_secret_key_base?.should be_false
              settings.secret_key_base.size.should be >= 32
            end
          end
        end

        it "is AMBER_SERVER_SECRET_KEY_BASE when that is set" do
          with_secret_variable("e" * 32) do
            load_settings(content, "production").secret_key_base.should eq "e" * 32
          end
        end

        it "is the secret code assigns later, such as one from a credentials directory" do
          with_secret_variable(nil) do
            settings = load_settings(content)
            settings.secret_key_base.size.should be >= 32
            settings.secret_key_base = "c" * 32
            settings.secret_key_base.should eq "c" * 32
            settings.server.secret_key_base.should eq "c" * 32
          end
        end
      end
    end

    context "with no settings file" do
      it "is random, or AMBER_SERVER_SECRET_KEY_BASE when that is set" do
        with_secret_variable(nil) { AppWithoutASettingsFile.load_settings.secret_key_base.size.should be >= 32 }
        with_secret_variable("e" * 32) { AppWithoutASettingsFile.load_settings.secret_key_base.should eq "e" * 32 }
      end
    end

    it "keeps the file's secret when AMBER_SERVER_SECRET_KEY_BASE is blank" do
      with_secret_variable(" ") do
        load_settings({"secret_key_base" => "f" * 32}.to_yaml).secret_key_base.should eq "f" * 32
        load_settings({"server" => {"secret_key_base" => "f" * 32}}.to_yaml).secret_key_base.should eq "f" * 32
      end
    end

    it "takes the variable over a V2 file, and a flat file over the variable" do
      with_secret_variable("e" * 32) do
        load_settings({"server" => {"secret_key_base" => "f" * 32}}.to_yaml).secret_key_base.should eq "e" * 32
        load_settings({"secret_key_base" => "f" * 32}.to_yaml).secret_key_base.should eq "f" * 32
      end
    end

    it "takes a secret assigned in code over the variable and the file" do
      with_secret_variable("e" * 32) do
        [{"server" => {"secret_key_base" => "f" * 32}}.to_yaml, {"secret_key_base" => "f" * 32}.to_yaml].each do |content|
          settings = load_settings(content)
          settings.secret_key_base = "c" * 32
          settings.secret_key_base.should eq "c" * 32

          settings = load_settings(content)
          settings.server.secret_key_base = "d" * 32
          settings.secret_key_base.should eq "d" * 32
        end
      end
    end

    {% unless flag?(:win32) %}
      it "takes a secret the app copies from its credentials directory over the variable and the file" do
        credentials = Amber::Configuration::CredentialsDirectory.new(File.expand_path("./spec/support/credentials/app_service"))
        with_secret_variable("e" * 32) do
          settings = load_settings({"server" => {"secret_key_base" => "f" * 32}}.to_yaml)
          settings.secret_key_base = credentials.read_credential("secret_key_base")
          settings.secret_key_base.should eq "fixture-secret-key-base-0123456789abcdef0123456789"
        end
      end
    {% end %}

    context "when code assigns an AppConfig" do
      it "keeps the file's secret when the new config has none, or a blank one" do
        with_secret_variable(nil) do
          [{"server" => {"secret_key_base" => "f" * 32}}.to_yaml, {"secret_key_base" => "f" * 32}.to_yaml].each do |content|
            ["name: assigned\n", "server:\n  secret_key_base: ' '\n"].each do |assigned_content|
              settings = load_settings(content)
              settings.app_config = Amber::Configuration::AppConfig.from_yaml(assigned_content)
              settings.has_a_configured_secret_key_base?.should be_true
              settings.secret_key_base.should eq "f" * 32
            end
          end
        end
      end

      it "keeps a secret set through settings.server before the assignment" do
        with_secret_variable(nil) do
          settings = load_settings("server:\n  port: 3000\n")
          settings.server.secret_key_base = "d" * 32
          settings.app_config = Amber::Configuration::AppConfig.from_yaml("name: assigned\n")
          settings.secret_key_base.should eq "d" * 32
        end
      end

      it "uses the new config's secret when it has one" do
        with_secret_variable(nil) do
          settings = load_settings({"secret_key_base" => "f" * 32}.to_yaml)
          settings.app_config = Amber::Configuration::AppConfig.from_yaml({"server" => {"secret_key_base" => "a" * 32}}.to_yaml)
          settings.secret_key_base.should eq "a" * 32
        end
      end
    end

    it "leaves server.secret_key_base as configured, so validate! still refuses production without one" do
      with_secret_variable(nil) do
        settings = load_settings("server:\n  port: 3000\n", "production")
        settings.secret_key_base.should_not be_empty
        # `Env.new` writes `AMBER_ENV`.
        earlier_environment = ENV["AMBER_ENV"]?
        begin
          expect_raises(Amber::Exceptions::ConfigurationError, "server.secret_key_base must be set in production") do
            settings.server.validate!(Amber::Environment::Env.new("production"))
          end
        ensure
          ENV["AMBER_ENV"] = earlier_environment
        end
      end
    end
  end
end
