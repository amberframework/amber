require "../../spec_helper"
require "../../support/tls_file_pairs"
require "file_utils"

# The app of spec/fixtures/tls/tls_files_app.cr, built once with "amber/tls"
# beside a fresh key and certificate.
private module TLSFilesApp
  FIXTURE_DIRECTORY = File.expand_path("../../fixtures/tls", __DIR__)

  @@work_directory : String?

  def self.key_file : String
    File.join(work_directory, "localhost_private_key.pem")
  end

  def self.cert_file : String
    File.join(work_directory, "localhost_chain.pem")
  end

  # Runs the app and returns the values it printed by their names.
  def self.run(arguments : Array(String)) : Hash(String, String)
    output = IO::Memory.new
    log = IO::Memory.new
    status = Process.run(File.join(work_directory, "tls_files_app"), arguments, env: {"AMBER_ENV" => "test"},
      chdir: work_directory, output: output, error: log)
    raise "tls_files_app #{arguments} ended with #{status}:\n#{output}\n#{log}" unless status.success?
    output.to_s.lines.select(&.matches?(/\A(key |answer=)/)).to_h do |line|
      name, _, value = line.partition('=')
      {name, String.from_json(value)}
    end
  end

  def self.remove : Nil
    @@work_directory.try { |directory| FileUtils.rm_rf(directory) }
  end

  private def self.work_directory : String
    @@work_directory ||= File.tempname("amber-tls-files").tap do |directory|
      Dir.mkdir_p(directory)
      run_or_raise("/bin/bash", [File.join(FIXTURE_DIRECTORY, "make_spec_chain.sh"), directory])
      run_or_raise(FixtureCompiler.executable, ["build", "--no-debug", File.join(FIXTURE_DIRECTORY, "tls_files_app.cr"),
                                                "-o", File.join(directory, "tls_files_app")])
    end
  end

  private def self.run_or_raise(command : String, arguments : Array(String)) : Nil
    output = IO::Memory.new
    status = Process.run(command, arguments, output: output, error: output)
    raise "#{command} #{arguments.join(' ')} failed:\n#{output}" unless status.success?
  end
end

Spec.after_suite { TLSFilesApp.remove }

private def with_tls_files_restored(&) : Nil
  settings = Amber.settings
  original_key_file = settings.ssl_key_file
  original_cert_file = settings.ssl_cert_file
  begin
    yield settings
  ensure
    settings.ssl_key_file = original_key_file
    settings.ssl_cert_file = original_cert_file
  end
end

describe "server.ssl.key_file and server.ssl.cert_file belong together" do
  context "in an app without \"amber/tls\"" do
    TLSFilePairs.each(__FILE__, __FILE__) do |name, key_file, cert_file|
      it "answers at startup for #{name}" do
        with_tls_files_restored do |settings|
          settings.ssl_key_file = key_file
          settings.ssl_cert_file = cert_file
          two_paths = "Amber::Exceptions::TLSNotCompiledIn: #{Amber::Exceptions::TLSNotCompiledIn.new(Amber::TLS::LISTENER).message}"
          TLSFilePairs.outcome_of(Amber::Server.instance).should eq TLSFilePairs.expected_outcome(name, two_paths)
        end
      end
    end
  end

  context "in an app with \"amber/tls\"" do
    it "answers at startup for every pair" do
      outcomes = TLSFilesApp.run(["walk", TLSFilesApp.key_file, TLSFilesApp.cert_file])

      outcomes.size.should eq 16
      outcomes.each { |name, outcome| {name, outcome}.should eq({name, TLSFilePairs.expected_outcome(name, "https")}) }
    end

    it "serves plain HTTP with neither file" do
      TLSFilesApp.run(["serve", "-", "-"]).should eq({"answer" => "http"})
    end

    it "serves HTTPS with both files" do
      TLSFilesApp.run(["serve", TLSFilesApp.key_file, TLSFilesApp.cert_file]).should eq({"answer" => "https"})
    end

    it "opens no port with only the key file" do
      TLSFilesApp.run(["serve", TLSFilesApp.key_file, "-"]).should eq({
        "answer" => "refused: server.ssl.cert_file is not set; #{TLSFilePairs::HOW_TO_REPAIR}",
      })
    end

    it "opens no port with only the certificate file" do
      TLSFilesApp.run(["serve", "-", TLSFilesApp.cert_file]).should eq({
        "answer" => "refused: server.ssl.key_file is not set; #{TLSFilePairs::HOW_TO_REPAIR}",
      })
    end
  end

  describe "ServerConfig#validate!" do
    it "refuses an empty certificate path from the environment when a key path is set" do
      earlier_value = ENV["AMBER_SERVER_SSL_CERT_FILE"]?
      config = Amber::Configuration::AppConfig.new
      config.server.ssl.key_file = __FILE__
      begin
        ENV["AMBER_SERVER_SSL_CERT_FILE"] = ""
        Amber::Configuration::EnvOverride.apply_all(config)
      ensure
        ENV["AMBER_SERVER_SSL_CERT_FILE"] = earlier_value
      end

      error = expect_raises(Amber::Exceptions::ConfigurationError) { config.server.validate! }
      error.message.should eq "server.ssl.cert_file is empty; #{TLSFilePairs::HOW_TO_REPAIR}"
    end

    it "reports a missing setting and a path that does not exist together" do
      config = Amber::Configuration::ServerConfig.new
      config.ssl.cert_file = "/nonexistent/amber-2512/cert.pem"

      error = expect_raises(Amber::Exceptions::ConfigurationError) { config.validate! }
      error.message.should eq "Configuration errors:\n" \
                              "  - server.ssl.key_file is not set; #{TLSFilePairs::HOW_TO_REPAIR}\n" \
                              "  - server.ssl.cert_file does not exist: /nonexistent/amber-2512/cert.pem"
    end
  end
end
