# Compiled and run by spec/support/held_connection_stories.cr for
# request_lifecycle_spec.cr and abandon_spec.cr. It tells each
# `HeldConnectionStory` with the TLS handshake held: `Amber::HTTP2::Client`
# reaches Amber's TLS 1.3 listener (Beryl) through a door that reads the
# client's first handshake bytes and holds them.
#
# Only the files these need are required, so the build stays small. Each
# story is printed under a `== protocol, name` heading.
require "../../../src/amber/exceptions/configuration_error"
require "../../../src/amber/configuration/http2_config"
require "../../../src/amber/http2"
require "../../../src/amber/server/ssl"
require "../../../src/amber/tls"
require "../../support/http2_held_connection_setup"

# Verifying a chain may take 50 ms of wall time in Beryl, which a busy machine
# can use up in an unoptimized build; the stories are not about that limit.
struct Beryl::Certificates::ChainVerification::Limits
  def largest_elapsed_time : Time::Span
    5.seconds
  end
end

LIST_OF_LONE_STORIES = [
  "no limits", "answered just inside the limit", "at the limit", "just past the limit",
  "opened as the limit passes", "failed as the limit passes", "abandoned", "abandoned before its socket",
  "abandoned as its connect starts", "abandoned as its connect starts, from another thread", "WebSocket at the limit",
  "failed as it is abandoned", "opened as it is abandoned", "abandoned after the answer",
]
LIST_OF_SHARED_STORIES = [
  "shared, starter abandons", "shared, joiner abandons", "shared, joiner abandons late",
  "shared, starter times out", "shared, joiner times out",
  "shared, both abandon", "shared, both time out",
]

# The directory make_spec_chain.sh wrote the chain into.
chain_directory = ARGV[0]
ca_file = File.join(chain_directory, "ca.pem")
chain_file = File.join(chain_directory, "localhost_chain.pem")
key_file = File.join(chain_directory, "localhost_private_key.pem")

{ {"HTTP/1.1", ["http/1.1"]}, {"HTTP/2", ["h2", "http/1.1"]} }.each do |protocol, list_of_alpn_protocols|
  server = Amber::HTTP2::DualProtocolServer.new(HeldConnectionHandler.new, Amber::Configuration::HTTP2Config.new)
  address = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, key_file, chain_file, false,
    list_of_alpn_protocols: list_of_alpn_protocols)
  spawn(name: "tls connection setup server") { server.listen }

  (LIST_OF_LONE_STORIES + LIST_OF_SHARED_STORIES).each do |name|
    context = ::Beryl::TLS::Context::Client.new
    context.ca_certificates = ca_file
    door = HeldConnectionDoor.new(address.port, hold_point: name.includes?("its connect starts") ? HeldConnectionStory.connect_hold_point(name) : HeldConnectionDoor::HoldPoint::Handshake)
    client = Amber::HTTP2::Client.new("127.0.0.1", door.port, context)
    # A lone HTTP/1.1 request runs on a dial that counts toward the cap.
    client.spec_know_http1_1 if protocol == "HTTP/1.1" && !name.starts_with?("shared")
    # A story that cannot go on fails its own example, not the others.
    steps = begin
      HeldConnectionStory.new(client, door).tell(name)
    rescue error
      "the story stopped: #{error.message}"
    end
    STDOUT.puts "== #{protocol}, #{name}", steps
  end
  server.close
end
STDOUT.puts "== end"
