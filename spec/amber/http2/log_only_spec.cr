require "../../spec_helper"
require "file_utils"

private def compile_logging_fixture(*, embed_control : Bool) : String
  output = IO::Memory.new
  list_of_arguments = ["build", "--no-codegen", "--no-color", "spec/fixtures/http2/log_only.cr"]
  list_of_arguments << "-Dembed_control" if embed_control
  status = Process.run(FixtureCompiler.executable, list_of_arguments, output: output, error: output)
  diagnostics = output.to_s
  status.success?.should be_true, diagnostics
  diagnostics
end

{% if flag?(:darwin) %}
  # A cached ECR helper could hide an application link flag leaking into its build.
  private def with_native_logging_build(*, define_symbol : Bool, & : Process::Status, String, String ->) : Nil
    directory = File.tempname("amber-log-only", nil)
    Dir.mkdir(directory, 0o700)
    begin
      binary = File.join(directory, "app")
      list_of_arguments = ["build", "--no-color", "spec/fixtures/http2/log_only.cr",
                           "--link-flags=-Wl,-u,_amber_application_only", "-o", binary]
      list_of_arguments << "-Dapplication_symbol" if define_symbol
      output = IO::Memory.new
      status = Process.run(FixtureCompiler.executable, list_of_arguments,
        env: {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache")}, output: output, error: output)
      yield status, output.to_s, binary
    ensure
      FileUtils.rm_rf(directory)
    end
  end
{% end %}

describe "Requiring Amber in a logging program" do
  context "at the boundary: the program logs without serving requests" do
    it "expands zero ECR templates" do
      compile_logging_fixture(embed_control: false).lines.count("amber.ecr.embed").should eq(0_u8)
    end
  end

  context "just past the boundary: the caller embeds one template" do
    it "observes exactly the deliberate expansion" do
      compile_logging_fixture(embed_control: true).lines.count("amber.ecr.embed").should eq(1_u8)
    end
  end

  {% if flag?(:darwin) %}
    context "at the boundary: only the application defines the required symbol" do
      it "links from a cold cache and logs exactly once" do
        with_native_logging_build(define_symbol: true) do |build, diagnostics, binary|
          build.success?.should be_true, diagnostics
          output = IO::Memory.new
          run = Process.run(binary, env: {"LOG_LEVEL" => "INFO"}, output: output, error: output)
          run.success?.should be_true, output.to_s
          output.to_s.lines.count { |line| line.ends_with?(" - amber-log-only") }.should eq(1_u8)
        end
      end
    end

    context "just past the boundary: the application omits the required symbol" do
      it "fails at the application link and names the missing symbol" do
        with_native_logging_build(define_symbol: false) do |build, diagnostics, binary|
          diagnostics.lines.count("amber.ecr.embed").should eq(0_u8)
          build.exit_code.should eq(1), diagnostics
          diagnostics.should contain(%("_amber_application_only", referenced from:))
          File.exists?(binary).should be_false
        end
      end
    end
  {% end %}
end
