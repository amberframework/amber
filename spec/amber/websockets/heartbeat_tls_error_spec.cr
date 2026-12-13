require "file_utils"
require "../../spec_helper"

# Builds spec/fixtures/websockets/heartbeat_tls_error_app.cr, which requires
# "amber/tls" (the suite does not), and runs it.
module HeartbeatTLSErrorProbe
  SOURCE = File.expand_path("../../fixtures/websockets/heartbeat_tls_error_app.cr", __DIR__)

  record Outcome, status : Process::Status, output : String do
    def value_for(key : String) : String?
      output.each_line do |line|
        line_key, separator, value = line.partition('=')
        return value if separator == "=" && line_key == key
      end
    end
  end

  def self.outcome : Outcome
    work_directory = File.tempname("amber-heartbeat-tls-error")
    Dir.mkdir_p(work_directory)
    binary = File.join(work_directory, "heartbeat_tls_error_app")

    build_output = IO::Memory.new
    build = Process.run(FixtureCompiler.executable, ["build", "--no-debug", SOURCE, "-o", binary],
      output: build_output, error: build_output)
    raise "#{SOURCE} did not compile:\n#{build_output}" unless build.success?

    run_output = IO::Memory.new
    status = Process.run(binary, env: {"AMBER_ENV" => nil}, chdir: work_directory,
      output: run_output, error: run_output)
    Outcome.new(status, run_output.to_s)
  ensure
    FileUtils.rm_rf(work_directory) if work_directory
  end
end

describe "the WebSocket heartbeat in an app that requires \"amber/tls\"" do
  it "disconnects once when the heartbeat or protocol close flush raises Beryl::TLS::Error" do
    outcome = HeartbeatTLSErrorProbe.outcome

    outcome.status.success?.should be_true, outcome.output
    outcome.value_for("registered_before").should eq "true"
    outcome.value_for("present_before").should eq "true"
    outcome.value_for("escaped").should eq("none"), outcome.output
    outcome.value_for("registered_after").should eq "false"
    outcome.value_for("closed").should eq "true"
    outcome.value_for("wire_closed").should eq "true"
    outcome.value_for("disconnects").should eq "1"
    outcome.value_for("present_after").should eq "false"
    outcome.value_for("reconnection_entry").should eq "true"

    # A fragmented PING requires a 1002 close (RFC 6455 §5.5) even when
    # writing that close to the TLS peer is the operation that fails.
    outcome.value_for("protocol_registered_before").should eq "true"
    outcome.value_for("protocol_present_before").should eq "true"
    outcome.value_for("protocol_disconnects_before").should eq "0"
    outcome.value_for("protocol_flushes_before").should eq "0"
    outcome.value_for("protocol_flushes_after").should eq "1"
    outcome.value_for("protocol_escaped").should eq("none"), outcome.output
    outcome.value_for("protocol_code").should eq "1002"
    outcome.value_for("protocol_registered_after").should eq "false"
    outcome.value_for("protocol_present_after").should eq "false"
    outcome.value_for("protocol_closed").should eq "true"
    outcome.value_for("protocol_wire_closed").should eq "true"
    outcome.value_for("protocol_disconnects_after").should eq "1"
  end
end
