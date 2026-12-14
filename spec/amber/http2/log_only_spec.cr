require "../../spec_helper"

private def compile_logging_fixture(*, embed_control : Bool) : String
  output = IO::Memory.new
  list_of_arguments = ["build", "--no-codegen", "--no-color", "spec/fixtures/http2/log_only.cr"]
  list_of_arguments << "-Dembed_control" if embed_control
  status = Process.run(FixtureCompiler.executable, list_of_arguments, output: output, error: output)
  diagnostics = output.to_s
  status.success?.should be_true, diagnostics
  diagnostics
end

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
end
