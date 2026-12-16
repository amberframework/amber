require "file_utils"
require "../../spec_helper"

# Compiles spec/fixtures/http2/tls_protocol_shutdown_app.cr, which requires
# "amber/tls" (the suite does not), and runs it once for every example.
module TLSProtocolShutdownProbe
  FIXTURE      = File.expand_path("../../fixtures/http2/tls_protocol_shutdown_app.cr", __DIR__)
  CHAIN_SCRIPT = File.expand_path("../../fixtures/tls/make_spec_chain.sh", __DIR__)

  # The most the live heap may grow over the 80 closes after the warm-up,
  # as the fixture measures it (decision 0068): the highest of 30 readings
  # on crystal-alpha (plain and with execution contexts) and Crystal 1.22.1,
  # plus 40 percent, rounded up to a KiB. Readings: 716,800 to 2,437,120
  # bytes. Growth does not scale with the closes (20, 80 and 240 closes read
  # alike), and 64 KiB kept per close fails this check.
  REPEAT_LIVE_HEAP_GROWTH_CEILING = 3_411_968_i64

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

# The fixture's results for a connection still choosing its protocol when
# `close` started: registered, then released; its slot freed; its client
# reading end of stream or a reset; no handler call; no descriptor left.
private def expect_closed_while_choosing(name : String, alpn : String, deadlines : Bool) : Nil
  outcome = TLSProtocolShutdownProbe.outcome
  prefix = "#{name}_deadlines_#{deadlines}_"
  unless alpn.empty?
    outcome.value_for("#{prefix}alpn").should eq(alpn), outcome.output
    outcome.value_for("#{prefix}server_handshake_finished").should eq("true"), outcome.output
  end
  outcome.value_for("#{prefix}pending_before_close").should eq("1"), outcome.output
  outcome.value_for("#{prefix}slots_before_close").should eq("1"), outcome.output
  outcome.value_for("#{prefix}pending_after_close").should eq("0"), outcome.output
  outcome.value_for("#{prefix}slots_after_close").should eq("0"), outcome.output
  {"eof", "reset"}.should contain(outcome.value_for("#{prefix}client")), outcome.output
  beside_client = outcome.value_for("#{prefix}descriptors_open_beside_client").try(&.to_i64?) || fail(outcome.output)
  beside_client.should be <= 1_i64, outcome.output
  outcome.value_for("#{prefix}handler_calls").should eq("0"), outcome.output
  outcome.value_for("#{prefix}http2_connections").should eq("0"), outcome.output
  outcome.value_for("#{prefix}listen_returned").should eq("true"), outcome.output
  descriptors_left = outcome.value_for("#{prefix}descriptors_left").try(&.to_i64?) || fail(outcome.output)
  descriptors_left.should be <= 0_i64, outcome.output
end

describe "TLS connections still choosing a protocol when the listener closes (#1942)" do
  it "runs the fixture to completion" do
    outcome = TLSProtocolShutdownProbe.outcome
    outcome.status.success?.should be_true, outcome.output
    outcome.value_for("done").should eq("true"), outcome.output
  end

  {false, true}.each do |deadlines|
    context "at the boundary: no ClientHello yet (deadlines: #{deadlines})" do
      it "frees the slot, closes the transport and never calls the handler" do
        expect_closed_while_choosing("no_hello", "", deadlines)
      end
    end

    context "at the boundary: handshake done, no HTTP bytes yet (deadlines: #{deadlines})" do
      it "frees the slot after http/1.1 was chosen in ALPN" do
        expect_closed_while_choosing("http1_silent", "http/1.1", deadlines)
      end

      it "frees the slot after h2 was chosen in ALPN" do
        expect_closed_while_choosing("h2_silent", "h2", deadlines)
      end
    end

    context "just past the boundary: a request already handed to HTTP/1.1 (deadlines: #{deadlines})" do
      it "lets its handler finish and answer 200 after close starts" do
        outcome = TLSProtocolShutdownProbe.outcome
        prefix = "http1_request_deadlines_#{deadlines}_"
        outcome.value_for("#{prefix}alpn").should eq("http/1.1"), outcome.output
        outcome.value_for("#{prefix}handler_entered").should eq("true"), outcome.output
        outcome.value_for("#{prefix}pending_before_close").should eq("0"), outcome.output
        outcome.value_for("#{prefix}status").should eq("200"), outcome.output
        outcome.value_for("#{prefix}body").should eq("finished"), outcome.output
        outcome.value_for("#{prefix}slots_after_close").should eq("0"), outcome.output
        outcome.value_for("#{prefix}listen_returned").should eq("true"), outcome.output
        descriptors_left = outcome.value_for("#{prefix}descriptors_left").try(&.to_i64?) || fail(outcome.output)
        descriptors_left.should be <= 0_i64, outcome.output
      end
    end
  end

  it "keeps descriptors and heap bounded across repeated closes" do
    outcome = TLSProtocolShutdownProbe.outcome
    outcome.value_for("repeat_closes").should eq("90"), outcome.output
    outcome.value_for("repeat_failures").should eq(""), outcome.output
    descriptor_growth = outcome.value_for("repeat_descriptor_growth").try(&.to_i64?) || fail(outcome.output)
    descriptor_growth.should be <= 0_i64, outcome.output
    growth = outcome.value_for("repeat_live_heap_growth_bytes").try(&.to_i64?) || fail(outcome.output)
    growth.should be <= TLSProtocolShutdownProbe::REPEAT_LIVE_HEAP_GROWTH_CEILING, outcome.output
  end
end
