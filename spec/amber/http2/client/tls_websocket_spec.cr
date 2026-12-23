require "file_utils"
require "../../../spec_helper"

# Compiles spec/fixtures/http2/tls_websocket_app.cr, which requires
# "amber/tls", and runs it: `Amber::HTTP2::Client#open_websocket` opens
# WebSockets over HTTP/2 (RFC 8441) on a TLS 1.3 listener that offers h2.
module TLSWebSocketProbe
  FIXTURE_DIRECTORY = File.expand_path("../../../fixtures/http2", __DIR__)
  CHAIN_SCRIPT      = File.expand_path("../../../fixtures/tls/make_spec_chain.sh", __DIR__)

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
    work_directory = File.tempname("amber-tls-websocket-app")
    Dir.mkdir_p(work_directory)
    binary = File.join(work_directory, "tls_websocket_app")
    source = File.join(FIXTURE_DIRECTORY, "tls_websocket_app.cr")

    build_output = IO::Memory.new
    build = Process.run(FixtureCompiler.executable, ["build", "--no-debug", source, "-o", binary], output: build_output, error: build_output)
    raise "#{source} did not compile:\n#{build_output}" unless build.success?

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

describe "Amber::HTTP2::Client#open_websocket over TLS 1.3" do
  it "runs the fixture to completion" do
    outcome = TLSWebSocketProbe.outcome
    outcome.status.success?.should be_true, outcome.output
  end

  it "round-trips a text message over h2 and closes cleanly" do
    outcome = TLSWebSocketProbe.outcome
    outcome.value_for("ws_text").should eq("echo over tls nil HTTP2"), outcome.output
  end

  it "carries a 1 MiB binary message each way under flow control" do
    outcome = TLSWebSocketProbe.outcome
    outcome.value_for("ws_large").should eq("true"), outcome.output
  end

  it "runs several WebSockets and a GET on one connection" do
    outcome = TLSWebSocketProbe.outcome
    outcome.value_for("ws_with_gets").should eq("echo n0,echo n1,echo n2 hello 1"), outcome.output
  end

  it "holds no read, outbound or tunnel buffer on a lone WebSocket between messages" do
    outcome = TLSWebSocketProbe.outcome
    outcome.value_for("ws_at_rest").should eq("read=0 outbound_copy=0 core_outbound=0 parser=0 tunnel=0 streams=1"), outcome.output
  end

  it "sends a lone WebSocket's messages after the first on send credit, each spending its DATA frame's bytes" do
    outcome = TLSWebSocketProbe.outcome
    outcome.value_for("ws_on_credit").should eq("16384,16282,16180,16078"), outcome.output
  end

  it "carries messages at the edges of the WebSocket header lengths and of the send credit each way" do
    outcome = TLSWebSocketProbe.outcome
    outcome.value_for("ws_message_sizes").should eq("0,1,125,126,16380,16381,65535,65536"), outcome.output
  end
end
