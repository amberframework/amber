require "file_utils"
require "../../spec_helper"
require "../../support/fixture_cleanup"

# An IO whose close raises *error*, for the FixtureCleanup examples.
private class FailingCloseIO < IO
  def initialize(@error : Exception)
  end

  def read(slice : Bytes) : Int32
    0
  end

  def write(slice : Bytes) : Nil
  end

  def close : Nil
    raise @error
  end
end

# A stop channel whose send raises *error*, for the FixtureCleanup examples.
private class FailingSendChannel < Channel(Nil)
  def initialize(@error : Exception)
    super(1)
  end

  def send(value : Nil) : self
    raise @error
  end
end

# Compiles spec/fixtures/http2/tls_http2_app.cr, which requires "amber/tls",
# and runs it: it serves HTTP/2 and HTTP/1.1 on one TLS 1.3 listener and
# reaches it with five ALPN offers: `h2, http/1.1`, the reversed
# `http/1.1, h2`, `h3` alone (refused with alert 120), and then, after that
# refusal, `http/1.1` alone and no ALPN extension.
module TLSHTTP2AppProbe
  FIXTURE_DIRECTORY = File.expand_path("../../fixtures/http2", __DIR__)
  CHAIN_SCRIPT      = File.expand_path("../../fixtures/tls/make_spec_chain.sh", __DIR__)

  record Outcome, status : Process::Status, output : String do
    def value_for(key : String) : String?
      output.each_line do |line|
        line_key, separator, value = line.partition('=')
        return value if separator == "=" && line_key == key
      end
    end
  end

  # The most bytes one handshake may allocate, client and server together,
  # as the fixture measures it (decision 0067): the highest reading of 20
  # runs on crystal-alpha and Crystal 1.22.1, plus 40 percent, rounded up
  # to a KiB. Readings: accepted 193,952 to 218,704; refused 43,184 to 58,832.
  REVERSED_HANDSHAKE_CEILING = 307_200_u64
  REFUSED_HANDSHAKE_CEILING  =  82_944_u64

  # Returns `nil` when *value*, the byte count the fixture printed for
  # *key*, is at most *ceiling*, and the failure message otherwise,
  # including when the fixture printed no count.
  def self.budget_failure(key : String, value : String?, ceiling : UInt64) : String?
    return "#{key} is missing: the fixture printed no measurement" unless value
    bytes = value.to_u64?
    return "#{key}=#{value.inspect} is not a byte count" unless bytes
    return if bytes <= ceiling
    "#{key}=#{bytes} is over its ceiling of #{ceiling} bytes"
  end

  @@outcome : Outcome? = nil

  def self.outcome : Outcome
    @@outcome ||= build_and_run
  end

  private def self.build_and_run : Outcome
    work_directory = File.tempname("amber-tls-http2-app")
    Dir.mkdir_p(work_directory)
    binary = File.join(work_directory, "tls_http2_app")
    source = File.join(FIXTURE_DIRECTORY, "tls_http2_app.cr")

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

describe "HTTP/2 over TLS" do
  it "runs the fixture to completion" do
    outcome = TLSHTTP2AppProbe.outcome
    outcome.status.success?.should be_true, outcome.output
  end

  it "serves a client that picks h2 in ALPN, over TLS 1.3" do
    outcome = TLSHTTP2AppProbe.outcome
    outcome.value_for("h2_alpn").should eq "h2"
    outcome.value_for("h2_tls_version").should eq "TLSv1.3"
  end

  # RFC 7301 §3.2. The server's preference controls the negotiated protocol.
  context "at the boundary: both protocols in client preference order" do
    it "selects h2 when the client puts http/1.1 first" do
      outcome = TLSHTTP2AppProbe.outcome
      outcome.value_for("reversed_alpn").should eq("h2"), outcome.output
    end
  end

  context "just past the boundary: no protocol in common" do
    it "receives the no_application_protocol alert for h3 alone" do
      outcome = TLSHTTP2AppProbe.outcome
      outcome.value_for("unsupported_alert").should eq("120"), outcome.output
      outcome.value_for("unsupported_message").should eq("the peer sent the alert NoApplicationProtocol"), outcome.output
    end
  end

  describe "ALPN handshake allocation (decision 0067)" do
    {"reversed_handshake_bytes"    => TLSHTTP2AppProbe::REVERSED_HANDSHAKE_CEILING,
     "unsupported_handshake_bytes" => TLSHTTP2AppProbe::REFUSED_HANDSHAKE_CEILING}.each do |key, ceiling|
      it "reports #{key} within its ceiling, and a ceiling one byte under the reading fails" do
        outcome = TLSHTTP2AppProbe.outcome
        value = outcome.value_for(key) || fail(outcome.output)
        TLSHTTP2AppProbe.budget_failure(key, value, ceiling).should be_nil, outcome.output
        measured = value.to_u64
        measured.should be > 0_u64, outcome.output
        TLSHTTP2AppProbe.budget_failure(key, value, measured - 1_u64).should eq("#{key}=#{measured} is over its ceiling of #{measured - 1_u64} bytes")
      end
    end

    it "samples each handshake five times, each one negotiating h2 or receiving alert 120" do
      outcome = TLSHTTP2AppProbe.outcome
      outcome.value_for("handshake_connections_at_start").should eq("0"), outcome.output
      outcome.value_for("reversed_alpn").should eq("h2"), outcome.output
      outcome.value_for("unsupported_alert").should eq("120"), outcome.output
      outcome.value_for("reversed_handshake_samples").try(&.split(',').size).should eq(5), outcome.output
      outcome.value_for("unsupported_handshake_samples").try(&.split(',').size).should eq(5), outcome.output
    end

    context "at the boundary: a reading equal to its ceiling" do
      it "passes" do
        TLSHTTP2AppProbe.budget_failure("reversed_handshake_bytes", "4096", 4096_u64).should be_nil
      end
    end

    context "just past the boundary: one byte over, or no reading" do
      it "fails one byte over the ceiling" do
        TLSHTTP2AppProbe.budget_failure("reversed_handshake_bytes", "4097", 4096_u64)
          .should eq("reversed_handshake_bytes=4097 is over its ceiling of 4096 bytes")
      end

      it "fails when the fixture printed no measurement or not a count" do
        TLSHTTP2AppProbe.budget_failure("unsupported_handshake_bytes", nil, 4096_u64)
          .should eq("unsupported_handshake_bytes is missing: the fixture printed no measurement")
        TLSHTTP2AppProbe.budget_failure("unsupported_handshake_bytes", "", 4096_u64)
          .should eq("unsupported_handshake_bytes=\"\" is not a byte count")
      end
    end
  end

  describe FixtureCleanup do
    describe ".close" do
      it "closes a live IO" do
        io = IO::Memory.new
        FixtureCleanup.close(io)
        io.closed?.should be_true
      end

      context "at the boundary: the IO::Error a peer that left first causes" do
        it "ignores IO::Error and its Socket::Error subclass" do
          FixtureCleanup.close(FailingCloseIO.new(IO::Error.new("Broken pipe"))).should be_nil
          FixtureCleanup.close(FailingCloseIO.new(Socket::Error.new("Connection reset by peer"))).should be_nil
        end
      end

      context "just past the boundary: any other exception from close" do
        it "propagates it" do
          error = expect_raises(ArgumentError, "unrelated") do
            FixtureCleanup.close(FailingCloseIO.new(ArgumentError.new("unrelated")))
          end
          error.message.should eq "unrelated"
        end
      end
    end

    describe ".signal_stop" do
      it "delivers the stop to the receiving fiber" do
        channel = Channel(Nil).new(1)
        FixtureCleanup.signal_stop(channel)
        channel.receive.should be_nil
      end

      context "at the boundary: a channel the fiber already closed" do
        it "ignores Channel::ClosedError" do
          channel = Channel(Nil).new(1)
          channel.close
          FixtureCleanup.signal_stop(channel)
          channel.closed?.should be_true
        end
      end

      context "just past the boundary: any other exception from send" do
        it "propagates it" do
          error = expect_raises(ArgumentError, "unrelated") do
            FixtureCleanup.signal_stop(FailingSendChannel.new(ArgumentError.new("unrelated")))
          end
          error.message.should eq "unrelated"
        end
      end
    end
  end

  it "serves a GET over HTTP/2 through the handler" do
    outcome = TLSHTTP2AppProbe.outcome
    outcome.value_for("h2_get_status").should eq "200"
    outcome.value_for("h2_get_body").should eq "GET /hello"
    outcome.value_for("h2_get_handled").should eq "yes"
  end

  it "serves a POST with a 100,000-byte body over HTTP/2" do
    outcome = TLSHTTP2AppProbe.outcome
    outcome.value_for("h2_post_status").should eq "200"
    outcome.value_for("h2_post_body_bytes").should eq (("POST /echo ").bytesize + 100_000).to_s
    outcome.value_for("h2_post_body_start").should eq "POST /echo p"
  end

  it "keeps a request body its handler reads only after later reads borrowed the pooled read buffer again" do
    outcome = TLSHTTP2AppProbe.outcome
    outcome.value_for("h2_late_body").should eq("POST /echo_late first second third"), outcome.output
  end

  context "at the boundary: only http/1.1" do
    it "serves HTTP/1.1 on the same listener to a client that offers only http/1.1" do
      outcome = TLSHTTP2AppProbe.outcome
      outcome.value_for("http1_after_h3_refusal").should eq("true"), outcome.output
      outcome.value_for("http1_alpn").should eq "http/1.1"
      outcome.value_for("http1_version").should eq "HTTP/1.1"
      outcome.value_for("http1_status").should eq "200"
      outcome.value_for("http1_body").should eq "GET /plain"
    end
  end

  describe "Amber::TLS::Backend.bind_listener" do
    context "at the boundary: the listener feeds an enabled dual-protocol server" do
      it "negotiates h2 by default and serves HTTP/2" do
        outcome = TLSHTTP2AppProbe.outcome
        outcome.value_for("h2_alpn").should eq("h2"), outcome.output
        outcome.value_for("h2_get_status").should eq("200"), outcome.output
      end

      it "honors an explicit HTTP/1.1 protocol list" do
        outcome = TLSHTTP2AppProbe.outcome
        bytes = outcome.value_for("restricted_binding_bytes") || fail(outcome.output)
        bytes.to_u64.should be <= 1_048_576_u64
        outcome.value_for("restricted_listener_alpn").should eq("http/1.1"), outcome.output
        outcome.value_for("restricted_listener_response").should eq("HTTP/1.1 200 GET /listener"), outcome.output
      end
    end

    context "just past the boundary: the server only speaks HTTP/1.1" do
      ["plain", "disabled", "restricted"].each do |label|
        it "refuses h2 alone on the #{label} listener with no_application_protocol" do
          outcome = TLSHTTP2AppProbe.outcome
          outcome.value_for("#{label}_alert").should eq("120"), outcome.output
          outcome.value_for("#{label}_message").should eq("the peer sent the alert NoApplicationProtocol"), outcome.output
        end

        it "serves HTTP/1.1 without ALPN after refusal on the #{label} listener" do
          outcome = TLSHTTP2AppProbe.outcome
          outcome.value_for("#{label}_omitted_alpn").should eq("none"), outcome.output
          outcome.value_for("#{label}_omitted_response").should eq("HTTP/1.1 200 GET /listener"), outcome.output
        end
      end

      it "negotiates and serves HTTP/1.1 on a plain HTTP::Server" do
        outcome = TLSHTTP2AppProbe.outcome
        bytes = outcome.value_for("plain_binding_bytes") || fail(outcome.output)
        bytes.to_u64.should be <= 1_048_576_u64
        outcome.value_for("plain_listener_alpn").should eq("http/1.1"), outcome.output
        outcome.value_for("plain_listener_response").should eq("HTTP/1.1 200 GET /listener"), outcome.output
      end

      it "negotiates and serves HTTP/1.1 when the dual server has HTTP/2 disabled" do
        outcome = TLSHTTP2AppProbe.outcome
        bytes = outcome.value_for("disabled_binding_bytes") || fail(outcome.output)
        bytes.to_u64.should be <= 1_048_576_u64
        outcome.value_for("disabled_listener_alpn").should eq("http/1.1"), outcome.output
        outcome.value_for("disabled_listener_response").should eq("HTTP/1.1 200 GET /listener"), outcome.output
      end
    end
  end

  it "closes a connection whose client stopped reading within the PING timeout and the close grace" do
    outcome = TLSHTTP2AppProbe.outcome
    outcome.value_for("stalled_connection_count").should eq "0"
    # PING timeout 0.5 s, plus `ServeConnection::CLOSE_GRACE_PERIOD`, plus
    # room for a loaded machine.
    limit = (0.5.seconds + Amber::HTTP2::ServeConnection::CLOSE_GRACE_PERIOD + 1.second).total_milliseconds
    closed_after = outcome.value_for("stalled_closed_after_ms").try(&.to_i) || Int32::MAX
    closed_after.should be <= limit
  end

  it "sends the whole body to a client that reads slowly and keeps sending during a drain" do
    outcome = TLSHTTP2AppProbe.outcome
    outcome.value_for("tls_drain_read_error").should eq("none"), outcome.output
    outcome.value_for("tls_drain_received").should eq("1048576"), outcome.output
    outcome.value_for("tls_drain_ended").should eq("true"), outcome.output
    outcome.value_for("tls_drain_client_seen_end").should eq("true"), outcome.output
  end

  context "just past the boundary: omitted ALPN extension" do
    it "serves HTTP/1.1 to a client that offers no ALPN" do
      outcome = TLSHTTP2AppProbe.outcome
      outcome.value_for("no_alpn_after_h3_refusal").should eq("true"), outcome.output
      outcome.value_for("no_alpn_alpn").should eq "none"
      outcome.value_for("no_alpn_version").should eq "HTTP/1.1"
      outcome.value_for("no_alpn_status").should eq "200"
      outcome.value_for("no_alpn_body").should eq "GET /plain"
    end
  end
end
