require "../../spec_helper"
require "log/spec"

# A server that starts by mistake listens until the deadline ends the run.
ExampleDeadline.cover_this_file

private MISSING_SECRET_MESSAGE = "server.secret_key_base is not set. Amber signs login cookies with it, " \
                                 "so the server does not start in production without one. " \
                                 "Run `openssl rand -hex 32` once and set the result as AMBER_SERVER_SECRET_KEY_BASE, " \
                                 "the same value for every process and host of this app."

# Runs the block as an app in *environment* whose settings file holds
# *content*, with `AMBER_SERVER_SECRET_KEY_BASE` set to *variable*, or unset.
private def with_app(content : String, environment : String = "production", variable : String? = nil, &) : Nil
  earlier_path = Amber.path
  earlier_variable = ENV["AMBER_SERVER_SECRET_KEY_BASE"]?
  directory = File.tempname("amber-production-secret")
  settings_file = File.join(directory, "#{environment}.yml")
  Dir.mkdir_p(directory)
  begin
    File.write(settings_file, content)
    ENV["AMBER_SERVER_SECRET_KEY_BASE"] = variable
    Amber.path = directory
    Amber.env = environment
    yield
  ensure
    ENV["AMBER_SERVER_SECRET_KEY_BASE"] = earlier_variable
    Amber.path = earlier_path
    Amber.env = :test
    File.delete?(settings_file)
    Dir.delete?(directory)
  end
end

private def build_custom_server : Amber::HTTP2::DualProtocolServer
  handler = HTTP::Server.build_middleware([Amber::Server.instance.handler] of HTTP::Handler)
  Amber::Server::BuildHTTPServer.new(handler, Amber.settings.server).perform
end

describe Amber::Server do
  describe "the secret at start" do
    list_of_files_without_a_secret = {
      "a V2 file with no secret"         => "server:\n  port: 3000\n",
      "a V2 file, empty secret"          => "server:\n  secret_key_base: ''\n",
      "a V2 file, secret of 32 spaces"   => "server:\n  secret_key_base: '#{" " * 32}'\n",
      "a flat file with no secret"       => "name: app\n",
      "a flat file, empty secret"        => "secret_key_base: ''\n",
      "a flat file, secret of 32 spaces" => "secret_key_base: '#{" " * 32}'\n",
    }

    list_of_files_without_a_secret.each do |description, content|
      it "refuses to start in production with #{description}" do
        [nil, "", "  "].each do |variable|
          with_app(content, variable: variable) do
            expect_raises(Amber::Exceptions::ConfigurationError, MISSING_SECRET_MESSAGE) { Amber::Server.instance.run }
            expect_raises(Amber::Exceptions::ConfigurationError, MISSING_SECRET_MESSAGE) { Amber::Server.instance.start }
          end
        end
      end

      it "passes the start checks in production with #{description} and AMBER_SERVER_SECRET_KEY_BASE" do
        with_app(content, variable: "e" * 64) { Amber::Server.instance.check_listener_settings! }
      end

      it "passes the start checks in development with #{description}, and warns" do
        with_app(content, environment: "development") do
          Amber::Server.instance.check_listener_settings!
          Log.capture("amber.server", :warn) do |logs|
            Amber::Server.warn_about_a_random_secret_key_base
            logs.check(:warn, /No secret_key_base is set/)
          end
        end
      end
    end

    list_of_files_without_a_secret.each do |description, content|
      it "refuses to build a custom server in production with #{description}" do
        [nil, "", "  "].each do |variable|
          with_app(content, variable: variable) do
            expect_raises(Amber::Exceptions::ConfigurationError, MISSING_SECRET_MESSAGE) { build_custom_server }
          end
        end
      end

      it "builds a custom server in development with #{description}, and warns once" do
        with_app(content, environment: "development") do
          Log.capture("amber.server", :warn) do |logs|
            build_custom_server.close
            logs.check(:warn, /No secret_key_base is set/)
            logs.empty
          end
        end
      end
    end

    it "builds a custom server in production with a secret, and does not warn" do
      with_app("server:\n  port: 3000\n", variable: "e" * 64) do
        Log.capture("amber.server", :warn) do |logs|
          build_custom_server.close
          logs.empty
        end
      end
    end

    it "passes the start checks in production with the secret in the file, and does not warn" do
      [{"server" => {"secret_key_base" => "f" * 64}}.to_yaml, {"secret_key_base" => "f" * 64}.to_yaml].each do |content|
        with_app(content) do
          Amber::Server.instance.check_listener_settings!
          Log.capture("amber.server", :warn) do |logs|
            Amber::Server.warn_about_a_random_secret_key_base
            logs.empty
          end
        end
      end
    end

    it "passes the start checks in production with a secret assigned in code" do
      with_app("server:\n  port: 3000\n") do
        Amber.settings.secret_key_base = "c" * 64
        Amber::Server.instance.check_listener_settings!
      end
    end
  end
end
