require "../../../src/amber"
require "../../../src/amber/tls"

private class ConformanceHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print "hello world"
  end
end

server = Amber::HTTP2::DualProtocolServer.new(ConformanceHandler.new, Amber::Configuration::HTTP2Config.new)
clear = server.bind_http2_only_tcp("127.0.0.1", 0)
secure = Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0, ARGV[0], ARGV[1], false)
STDOUT.puts "#{clear.port} #{secure.port}"
STDOUT.flush
server.listen
