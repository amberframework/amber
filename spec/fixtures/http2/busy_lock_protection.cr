# Prints, for the connection's lock and the inline tunnel sweep's, whether
# this build checks who holds it. spec/amber/http2/busy_lock_protection_spec.cr
# builds it with the flags of each kind of build.
require "../../../src/amber"

private class UnusedHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
  end
end

# A lock that records its holder refuses to be released by another fiber.
private def describe_protection_of(lock : Mutex) : String
  outcome = Channel(String).new
  lock.lock
  spawn do
    lock.unlock
    outcome.send("unchecked")
  rescue
    outcome.send("checked")
  end
  outcome.receive
end

policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
connection = Amber::HTTP2::ServeConnection.new(IO::Memory.new, UnusedHandler.new, policy)
STDOUT.puts "connection #{describe_protection_of(connection.@lock)}"
STDOUT.puts "sweep #{describe_protection_of(Amber::HTTP2::InlineTunnelSweep.new.@lock)}"
