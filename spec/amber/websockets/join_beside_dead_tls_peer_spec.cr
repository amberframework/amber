require "file_utils"
require "../../spec_helper"

# Builds the fixture app, which requires "amber/tls" (the suite does not),
# and runs it.
describe "a room with a dead TLS peer, in an app that requires \"amber/tls\"" do
  it "runs a joining socket's after_join and reaches the live peers" do
    source = File.expand_path("../../fixtures/websockets/join_beside_dead_tls_peer_app.cr", __DIR__)
    work_directory = File.tempname("amber-dead-tls-peer")
    Dir.mkdir_p(work_directory)
    binary = File.join(work_directory, "join_beside_dead_tls_peer_app")
    output = IO::Memory.new

    build = Process.run(FixtureCompiler.executable, ["build", "--no-debug", source, "-o", binary], output: output, error: output)
    build.success?.should be_true, output.to_s
    status = Process.run(binary, env: {"AMBER_ENV" => nil}, chdir: work_directory, output: output, error: output)

    status.success?.should be_true, output.to_s
    list_of_results = output.to_s.lines
    list_of_results.should contain "after_join_ran=true"
    list_of_results.should contain "live_peer_got_diff=true"
    list_of_results.should contain "live_peer_got_broadcast=true"
  ensure
    FileUtils.rm_rf(work_directory) if work_directory
  end
end
