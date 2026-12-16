require "file_utils"
require "../../spec_helper"

# The suite has already loaded Amber.settings. Each first read runs in a
# separate process, built once from the fixture, so a prior configuration
# cannot satisfy the check.
private PROBE_DIRECTORY = File.tempname("amber-environment-probe")

Spec.after_suite { FileUtils.rm_rf(PROBE_DIRECTORY) }

private def probe_binary : String
  binary = File.join(PROBE_DIRECTORY, "read-settings")
  return binary if File.exists?(binary)

  Dir.mkdir_p(PROBE_DIRECTORY)
  output = IO::Memory.new
  build = Process.run(FixtureCompiler.executable,
    ["build", "spec/fixtures/environment/missing_file.cr", "-o", binary],
    output: output, error: output)
  build.success?.should be_true, output.to_s
  binary
end

# Yields a fresh, empty application root (its real path) for one example.
private def with_root(& : String ->) : Nil
  directory = File.tempname("amber-environment")
  Dir.mkdir_p(directory)
  begin
    root = if File.responds_to?(:realpath)
             File.realpath(directory)
           else
             File.real_path(directory)
           end
    yield root
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def run_probe(working_directory : String, environment : String, *, directory : String? = nil,
                      amber_root : String? = nil, override_secret : Bool = false,
                      port : String? = nil, key_variable : Bool = true) : {Int32, Array(String)}
  variables = {"AMBER_ENV" => environment, "LOG_LEVEL" => "INFO"}
  variables["AMBER_ENCRYPTION_KEY"] = "e" * 32 if key_variable
  variables["PROBE_DIRECTORY"] = directory if directory
  variables["AMBER_ROOT"] = amber_root if amber_root
  variables["AMBER_SERVER_SECRET_KEY_BASE"] = "s" * 64 if override_secret
  variables["AMBER_SERVER_PORT"] = port if port
  output = IO::Memory.new
  run = Process.run(probe_binary, env: variables, clear_env: true, chdir: working_directory, output: output, error: output)
  {run.exit_code, output.to_s.lines}
end

private def read_settings(working_directory : String, environment : String, expected_port : UInt16, *,
                          directory : String? = nil, amber_root : String? = nil,
                          override_secret : Bool = false, port : String? = nil,
                          key_variable : Bool = true) : Array(String)
  exit_code, lines = run_probe(working_directory, environment, directory: directory, amber_root: amber_root,
    override_secret: override_secret, port: port, key_variable: key_variable)
  exit_code.should eq(0), lines.join("\n")
  first_read = lines.index(&.ends_with?(" - loaded=false->true host=localhost port=#{expected_port} configured=#{override_secret}"))
  first_read.should_not be_nil, lines.join("\n")
  lines.any?(&.ends_with?(" - override=true")).should be_true, lines.join("\n") if override_secret
  second_read = lines.index(&.ends_with?(" - cached=true port=4212"))
  second_read.should_not be_nil, lines.join("\n")
  return [] of String unless first_read && second_read

  # The warning belongs to the first lookup: it must come before the first
  # read's marker, and nothing may warn from that marker to the process end.
  warnings_after_first_read = lines[first_read..].select(&.includes?(" WARN "))
  warnings_after_first_read.should be_empty, lines.join("\n")
  lines[0...first_read].select(&.includes?(" WARN ")).map { |line| line.partition(" WARN ")[2] }
end

# Runs a probe that must refuse to start and returns the refusal it logged:
# the exception class and message. Nothing may warn before it.
private def read_refusal(working_directory : String, environment : String, *,
                         directory : String? = nil, amber_root : String? = nil) : String
  exit_code, lines = run_probe(working_directory, environment, directory: directory, amber_root: amber_root)
  exit_code.should eq(1), lines.join("\n")
  lines.select(&.includes?(" WARN ")).should be_empty, lines.join("\n")
  list_of_refusals = lines.select(&.includes?(" - refused ")).map { |line| line.partition(" - refused ")[2] }
  list_of_refusals.size.should eq(1), lines.join("\n")
  list_of_refusals.first? || ""
end

private def missing_file_warning(root : String, directory : String, environment : String) : String
  "- amber.environment: Environment file missing for #{environment} at #{root}/#{directory}/#{environment}.yml " \
  "or #{root}/#{directory}/.#{environment}.enc. Using default settings."
end

private def missing_file_refusal(root : String, directory : String, environment : String) : String
  "Amber::Exceptions::EnvironmentFileMissing: Environment file missing for #{environment}: " \
  "Amber looked for #{root}/#{directory}/#{environment}.yml and #{root}/#{directory}/.#{environment}.enc. " \
  "Outside development and test Amber does not start on default settings; " \
  "add one of these files, or set AMBER_ROOT to the application's root directory."
end

describe "Amber.settings" do
  context "at the boundary: development and test start on the defaults with one warning (#2128)" do
    {"development" => "development", "test" => "test", "DEVELOPMENT" => "development"}.each do |variable, environment|
      it "warns once naming both paths for AMBER_ENV=#{variable}, and reads the file once it exists" do
        with_root do |root|
          directory = "config/environments"
          list_of_warnings = read_settings(root, variable, 3000_u16)
          list_of_warnings.should eq([missing_file_warning(root, directory, environment)])
          Dir.mkdir_p(File.join(root, directory))
          File.write(File.join(root, directory, "#{environment}.yml"), "server:\n  port: 4214\n")
          read_settings(root, variable, 4214_u16).should be_empty
        end
      end
    end

    it "names the custom directory on fallback and keeps a supplied secret" do
      with_root do |root|
        directory = "custom settings"
        list_of_warnings = read_settings(root, "development", 3000_u16, directory: directory, override_secret: true)
        list_of_warnings.should eq([missing_file_warning(root, directory, "development")])
      end
    end
  end

  context "just past the boundary: every other environment refuses to start (#2128)" do
    %w(production staging testing dev).each do |environment|
      it "raises EnvironmentFileMissing naming both paths for AMBER_ENV=#{environment}" do
        with_root do |root|
          read_refusal(root, environment).should eq(missing_file_refusal(root, "config/environments", environment))
        end
      end
    end

    it "names the custom directory in the refusal" do
      with_root do |root|
        directory = "custom settings"
        read_refusal(root, "production", directory: directory).should eq(missing_file_refusal(root, directory, "production"))
      end
    end
  end

  context "with an environment file present outside development and test" do
    it "uses production YAML silently" do
      with_root do |root|
        directory = "config/environments"
        Dir.mkdir_p(File.join(root, directory))
        File.write(File.join(root, directory, "production.yml"), "server:\n  port: 4211\n")
        read_settings(root, "production", 4211_u16).should be_empty
      end
    end

    it "uses encrypted settings silently when only .production.enc exists" do
      with_root do |root|
        directory = "config/environments"
        Dir.mkdir_p(File.join(root, directory))
        Amber::Support::FileEncryptor.write(File.join(root, directory, ".production.enc"), "server:\n  port: 4213\n", "e" * 32)
        read_settings(root, "production", 4213_u16).should be_empty
      end
    end

    it "applies AMBER_* variables over the guide's smallest production file" do
      with_root do |root|
        directory = "config/environments"
        Dir.mkdir_p(File.join(root, directory))
        File.write(File.join(root, directory, "production.yml"), "name: \"my_app\"\nserver: {}\n")
        read_settings(root, "production", 4217_u16, port: "4217").should be_empty
      end
    end
  end

  context "with AMBER_ROOT (#2129)" do
    it "reads the configuration from AMBER_ROOT when started in another directory" do
      with_root do |root|
        with_root do |elsewhere|
          Dir.mkdir_p(File.join(root, "config/environments"))
          File.write(File.join(root, "config/environments/production.yml"), "server:\n  port: 4215\n")
          read_settings(elsewhere, "production", 4215_u16, amber_root: root).should be_empty
          read_refusal(elsewhere, "production").should eq(missing_file_refusal(elsewhere, "config/environments", "production"))
        end
      end
    end

    it "decrypts the root's .production.enc with the root's .encryption_key when started elsewhere (#2229)" do
      with_root do |root|
        with_root do |elsewhere|
          Dir.mkdir_p(File.join(root, "config/environments"))
          Amber::Support::FileEncryptor.write(File.join(root, "config/environments/.production.enc"), "server:\n  port: 4218\n", "k" * 32)
          File.write(File.join(root, ".encryption_key"), "#{"k" * 32}\n")
          read_settings(elsewhere, "production", 4218_u16, amber_root: root, key_variable: false).should be_empty
        end
      end
    end

    it "lets an assigned Amber.path win over AMBER_ROOT" do
      with_root do |root|
        directory = "assigned"
        Dir.mkdir_p(File.join(root, directory))
        File.write(File.join(root, directory, "production.yml"), "server:\n  port: 4216\n")
        read_settings(root, "production", 4216_u16, directory: directory, amber_root: File.join(root, "missing")).should be_empty
      end
    end

    it "refuses to start when AMBER_ROOT is not a directory the process can enter and read" do
      with_root do |root|
        missing = File.join(root, "missing")
        read_refusal(root, "development", amber_root: missing).should eq(
          "Amber::Exceptions::AmberRootNotReadable: AMBER_ROOT is #{missing.inspect}, which is not a directory this process can enter and read. " \
          "Set AMBER_ROOT to the application's root directory (the one that holds config/environments), " \
          "or unset it to look in the working directory.")
      end
    end
  end
end
