require "file_utils"
require "../../spec_helper"

# The suite has already loaded Amber.settings. Start a separate process for
# each first read so a prior configuration cannot satisfy the check.
private def with_settings_probe(& : String, String ->) : Nil
  directory = File.tempname("amber-environment")
  Dir.mkdir_p(directory)
  begin
    root = if File.responds_to?(:realpath)
             File.realpath(directory)
           else
             File.real_path(directory)
           end
    binary = File.join(root, "read-settings")
    output = IO::Memory.new
    build = Process.run(FixtureCompiler.executable,
      ["build", "spec/fixtures/environment/missing_file.cr", "-o", binary],
      output: output, error: output)
    build.success?.should be_true, output.to_s
    yield root, binary
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def read_settings(root : String, binary : String, environment : String,
                          directory : String, expected_port : UInt16, *,
                          override_secret : Bool = false) : Array(String)
  variables = {"AMBER_ENV" => environment, "LOG_LEVEL" => "INFO", "AMBER_ENCRYPTION_KEY" => "e" * 32}
  variables["PROBE_DIRECTORY"] = directory unless directory == "config/environments"
  variables["AMBER_SERVER_SECRET_KEY_BASE"] = "s" * 64 if override_secret
  output = IO::Memory.new
  run = Process.run(binary, env: variables, clear_env: true, chdir: root, output: output, error: output)
  run.exit_code.should eq(0), output.to_s
  lines = output.to_s.lines
  first_read = lines.index(&.ends_with?(" - loaded=false->true host=localhost port=#{expected_port} configured=#{override_secret}"))
  first_read.should_not be_nil, output.to_s
  lines.any?(&.ends_with?(" - override=true")).should be_true, output.to_s if override_secret
  second_read = lines.index(&.ends_with?(" - cached=true port=4212"))
  second_read.should_not be_nil, output.to_s
  return [] of String unless first_read && second_read

  # The warning belongs to the first lookup: it must come before the first
  # read's marker, and nothing may warn from that marker to the process end.
  warnings_after_first_read = lines[first_read..].select(&.includes?(" WARN "))
  warnings_after_first_read.should be_empty, output.to_s
  lines[0...first_read].select(&.includes?(" WARN ")).map { |line| line.partition(" WARN ")[2] }
end

describe "Amber.settings" do
  context "at the boundary: one readable environment file" do
    it "uses production YAML silently and warns once when that file is missing" do
      with_settings_probe do |root, binary|
        directory = "config/environments"
        list_of_warnings = read_settings(root, binary, "production", directory, 3000_u16)
        list_of_warnings.should eq(["- amber.environment: Environment file missing for production at #{root}/#{directory}/production.yml. Using default settings."])
        Dir.mkdir_p(File.join(root, directory))
        File.write(File.join(root, directory, "production.yml"), "server:\n  port: 4211\n")
        read_settings(root, binary, "production", directory, 4211_u16).should be_empty
      end
    end

    it "uses encrypted settings silently and preserves a supplied secret on fallback" do
      with_settings_probe do |root, binary|
        directory = "config/environments"
        list_of_warnings = read_settings(root, binary, "production", directory, 3000_u16, override_secret: true)
        list_of_warnings.should eq(["- amber.environment: Environment file missing for production at #{root}/#{directory}/production.yml. Using default settings."])
        Dir.mkdir_p(File.join(root, directory))
        Amber::Support::FileEncryptor.write(File.join(root, directory, ".production.enc"), "server:\n  port: 4213\n", "e" * 32)
        read_settings(root, binary, "production", directory, 4213_u16).should be_empty
      end
    end
  end

  context "just past the boundary: both settings files are missing" do
    it "names the custom directory and development environment only on fallback" do
      with_settings_probe do |root, binary|
        directory = "custom settings"
        list_of_warnings = read_settings(root, binary, "development", directory, 3000_u16)
        list_of_warnings.should eq(["- amber.environment: Environment file missing for development at #{root}/#{directory}/development.yml. Using default settings."])
        Dir.mkdir_p(File.join(root, directory))
        File.write(File.join(root, directory, "development.yml"), "server:\n  port: 4214\n")
        read_settings(root, binary, "development", directory, 4214_u16).should be_empty
      end
    end
  end
end
