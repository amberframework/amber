require "file_utils"
require "../../../spec_helper"

# Compiles spec/fixtures/http2/tls_http2_client_app.cr, which requires
# "amber/tls", and runs it: `Amber::HTTP2::Client` reaches a TLS 1.3
# listener that offers h2 (and speaks HTTP/2), then one that offers only
# http/1.1 (and carries on over HTTP/1.1).
module TLSHTTP2ClientProbe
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
    work_directory = File.tempname("amber-tls-http2-client-app")
    Dir.mkdir_p(work_directory)
    binary = File.join(work_directory, "tls_http2_client_app")
    source = File.join(FIXTURE_DIRECTORY, "tls_http2_client_app.cr")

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

describe "Amber::HTTP2::Client over TLS" do
  it "runs the fixture to completion" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.status.success?.should be_true, outcome.output
  end

  it "speaks HTTP/2 to a server that picks h2 in ALPN" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("h2_protocol").should eq("HTTP2"), outcome.output
    outcome.value_for("h2_get").should eq("200 hello HTTP/1.1 HTTP/2"), outcome.output
  end

  it "sends a 200,000-byte body and reads a 3 MiB response under flow control" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("h2_post").should eq("200 200000 true"), outcome.output
    outcome.value_for("h2_large").should eq("3145728 true"), outcome.output
  end

  it "answers HEAD and 204 without a body" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("h2_head").should eq(%(200 "")), outcome.output
    outcome.value_for("h2_empty").should eq("204 nil"), outcome.output
  end

  it "decodes gzip and Brotli responses" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("h2_gzip").should eq("true"), outcome.output
    outcome.value_for("h2_br").should eq("true"), outcome.output
  end

  it "carries 100 concurrent requests on one connection" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("h2_concurrent").should eq("100 1"), outcome.output
  end

  it "refuses a server whose certificate the context does not trust" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("untrusted").to_s.should start_with("Amber::HTTP2::Client::ConnectionFailedError")
  end

  it "carries on over HTTP/1.1 with a server that offers only http/1.1" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("http1_protocol").should eq("HTTP1_1"), outcome.output
    outcome.value_for("http1_get").should eq("200 hello HTTP/1.1 HTTP/1.1"), outcome.output
    outcome.value_for("http1_post").should eq("200 ping"), outcome.output
    outcome.value_for("http1_gzip").should eq("true"), outcome.output
    outcome.value_for("http1_empty").should eq("204"), outcome.output
    outcome.value_for("http1_stream").should eq("100000"), outcome.output
    outcome.value_for("http1_after_stream").should eq("hello HTTP/1.1"), outcome.output
  end
  it "closes a TLS session holding unread plaintext before reuse (closes_a_tls_session_holding_unread_plaintext_before_reuse)" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("http1_stray_first").should eq("ok"), outcome.output
    outcome.value_for("http1_stray_second").should eq("hello HTTP/1.1"), outcome.output
    outcome.value_for("http1_stray_new_connection").should eq("true"), outcome.output
  end

  it "reuses a clean TLS session (reuses_a_clean_tls_session)" do
    outcome = TLSHTTP2ClientProbe.outcome
    ports = outcome.value_for("http1_clean_ports").to_s.split(' ')
    ports.size.should eq(2), outcome.output
    ports[0].should_not be_empty, outcome.output
    ports[1].should eq(ports[0]), outcome.output
  end

  it "counts the bytes a TLS session writes below the TLS layer" do
    outcome = TLSHTTP2ClientProbe.outcome
    outcome.value_for("tls_counted_bytes").should eq("true"), outcome.output
  end

  it "closes at once while a request is blocked writing its body over TLS" do
    outcome = TLSHTTP2ClientProbe.outcome
    closed_after = outcome.value_for("http1_close_while_writing_ms").try(&.to_i) || Int32::MAX
    closed_after.should be < 200
    outcome.value_for("http1_close_while_writing_outcome").should eq("Amber::HTTP2::Client::ConnectionLostError"), outcome.output
  end
end
