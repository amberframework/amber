require "file_utils"
require "../../spec_helper"

# Compiles spec/fixtures/http2/tls_protocol_shutdown_app.cr, which requires
# "amber/tls" (the suite does not), and runs it once for every example.
module TLSProtocolShutdownProbe
  FIXTURE      = File.expand_path("../../fixtures/http2/tls_protocol_shutdown_app.cr", __DIR__)
  CHAIN_SCRIPT = File.expand_path("../../fixtures/tls/make_spec_chain.sh", __DIR__)

  # The most the heap may grow over the repeated closes after the warm-up
  # (decision 0068).
  REPEAT_HEAP_GROWTH_CEILING = 1_048_576_i64

  record Outcome, status : Process::Status, output : String do
    def value_for(key : String) : String?
      output.each_line do |line|
        line_key, separator, value = line.partition('=')
        return value if separator == "=" && line_key == key
      end
    end
  end

  @@outcome : Outcome? = nil

  def self.outcome : Outcome
    @@outcome ||= build_and_run
  end

  private def self.build_and_run : Outcome
    work_directory = File.tempname("amber-tls-protocol-shutdown")
    Dir.mkdir_p(work_directory)
    binary = File.join(work_directory, "tls_protocol_shutdown_app")

    build_output = IO::Memory.new
    build = Process.run(FixtureCompiler.executable, ["build", "--no-debug", FIXTURE, "-o", binary], output: build_output, error: build_output)
    raise "#{FIXTURE} did not compile:\n#{build_output}" unless build.success?

    # A fresh chain for each run, so no private key is committed.
    chain_directory = File.join(work_directory, "chain")
    Dir.mkdir_p(chain_directory)
    chain_output = IO::Memory.new
    made = Process.run("/bin/bash", [CHAIN_SCRIPT, chain_directory], output: chain_output, error: chain_output)
    raise "make_spec_chain.sh failed:\n#{chain_output}" unless made.success?

    run_output = IO::Memory.new
    status = Process.run(binary, [chain_directory], env: {"AMBER_ENV" => nil}, chdir: work_directory,
      output: run_output, error: run_output)
    Outcome.new(status, run_output.to_s)
  ensure
    FileUtils.rm_rf(work_directory) if work_directory
  end
end

describe "TLS connections still choosing a protocol when the listener closes (#1942)" do
  it "runs the fixture to completion" do
    outcome = TLSProtocolShutdownProbe.outcome
    outcome.status.success?.should be_true, outcome.output
    outcome.value_for("done").should eq("true"), outcome.output
  end

  {false, true}.each do |deadlines|
    {"no_hello" => "", "http1_silent" => "http/1.1", "h2_silent" => "h2"}.each do |name, alpn|
      it "frees #{name}'s slot, closes its transport and never calls the handler (deadlines: #{deadlines})" do
        outcome = TLSProtocolShutdownProbe.outcome
        prefix = "#{name}_deadlines_#{deadlines}_"
        outcome.value_for("#{prefix}alpn").should eq(alpn), outcome.output unless alpn.empty?
        outcome.value_for("#{prefix}pending_before_close").should eq("1"), outcome.output
        outcome.value_for("#{prefix}slots_before_close").should eq("1"), outcome.output
        outcome.value_for("#{prefix}pending_after_close").should eq("0"), outcome.output
        outcome.value_for("#{prefix}slots_after_close").should eq("0"), outcome.output
        {"eof", "reset"}.should contain(outcome.value_for("#{prefix}client")), outcome.output
        outcome.value_for("#{prefix}handler_calls").should eq("0"), outcome.output
        outcome.value_for("#{prefix}http2_connections").should eq("0"), outcome.output
        outcome.value_for("#{prefix}listen_returned").should eq("true"), outcome.output
        outcome.value_for("#{prefix}descriptors_left").should eq("0"), outcome.output
      end
    end
  end

  it "keeps descriptors and heap bounded across repeated closes" do
    outcome = TLSProtocolShutdownProbe.outcome
    outcome.value_for("repeat_closes").should eq("90"), outcome.output
    outcome.value_for("repeat_failures").should eq(""), outcome.output
    outcome.value_for("repeat_descriptor_growth").should eq("0"), outcome.output
    growth = outcome.value_for("repeat_heap_growth_bytes").try(&.to_i64?) || fail(outcome.output)
    growth.should be <= TLSProtocolShutdownProbe::REPEAT_HEAP_GROWTH_CEILING
  end
end
