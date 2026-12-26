require "file_utils"
require "./fixture_compiler"
require "./http2_held_connection_setup"

# Runs a `HeldConnectionStory` over TCP in this process, or over TLS in
# spec/fixtures/http2/tls_connection_setup_app.cr, which is compiled and run
# once for all the examples that read it.
module HeldConnectionStories
  FIXTURE_SOURCE = File.expand_path("../fixtures/http2/tls_connection_setup_app.cr", __DIR__)
  CHAIN_SCRIPT   = File.expand_path("../fixtures/tls/make_spec_chain.sh", __DIR__)

  @@tls_output : String? = nil

  # Returns the steps of the story called *name* over *setup* ("TCP" or
  # "TLS") and *protocol* ("HTTP/1.1" or "HTTP/2").
  def self.tell(setup : String, protocol : String, name : String) : String
    setup == "TLS" ? tell_over_tls(protocol, name) : tell_over_tcp(protocol, name, HeldConnectionStory.connect_hold_point(name))
  end

  # Returns the steps of the story called *name* over plaintext, held at
  # *hold_point*.
  def self.tell_over_tcp(protocol : String, name : String, hold_point : HeldConnectionDoor::HoldPoint) : String
    http2_settings = Amber::Configuration::HTTP2Config.new
    http2_settings.serves_h2c = true
    server = Amber::HTTP2::DualProtocolServer.new(HeldConnectionHandler.new, http2_settings)
    address = server.bind_tcp("127.0.0.1", 0)
    spawn(name: "held connection upstream") { server.listen }
    door = HeldConnectionDoor.new(address.port, hold_point: hold_point)
    client = Amber::HTTP2::Client.new("127.0.0.1", door.port, h2c: protocol == "HTTP/2")
    # A lone HTTP/1.1 request runs on a dial that counts toward the cap.
    client.spec_know_http1_1 if protocol == "HTTP/1.1" && !name.starts_with?("shared")
    HeldConnectionStory.new(client, door).tell(name)
  ensure
    server.try &.close
  end

  private def self.tell_over_tls(protocol : String, name : String) : String
    output = @@tls_output ||= run_fixture
    _, heading, rest = output.partition("== #{protocol}, #{name}\n")
    raise "the fixture did not tell #{protocol}, #{name}:\n#{output}" if heading.empty?
    rest.partition("\n==").first
  end

  private def self.run_fixture : String
    work_directory = File.tempname("amber-tls-connection-setup-app")
    chain_directory = File.join(work_directory, "chain")
    Dir.mkdir_p(chain_directory)
    binary = File.join(work_directory, "tls_connection_setup_app")
    run(FixtureCompiler.executable, ["build", "--no-debug", FIXTURE_SOURCE, "-o", binary])
    # A fresh chain for each run, so no private key is committed.
    run("/bin/bash", [CHAIN_SCRIPT, chain_directory])
    run(binary, [chain_directory])
  ensure
    FileUtils.rm_rf(work_directory) if work_directory
  end

  private def self.run(program : String, list_of_arguments : Array(String)) : String
    output = IO::Memory.new
    status = Process.run(program, list_of_arguments, env: {"AMBER_ENV" => nil}, output: output, error: output)
    raise "#{program} #{list_of_arguments.join(' ')} failed:\n#{output}" unless status.success?
    output.to_s
  end
end
