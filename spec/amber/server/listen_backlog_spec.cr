require "../../spec_helper"
require "../../support/listen_backlog_reader"

# Records every listener bound to it, so a spec can read the backlog the
# listener asked for.
class HTTPServerThatRecordsListeners < HTTP::Server
  getter list_of_listeners = [] of Socket::Server

  def bind(socket : Socket::Server) : Nil
    @list_of_listeners << socket
    super
  end
end

describe "server.listen_backlog" do
  it "is the backlog of the plain-HTTP listener" do
    server = HTTP::Server.new { |context| context.response.print "ok" }
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true, listen_backlog: 77)
    begin
      backlog = ListenBacklogReader.backlog_of_port(address.port)
      backlog.should_not be_nil, "the kernel's listen backlog for port #{address.port} could not be read (netstat or ss)"
      backlog.should eq(77)
    ensure
      server.close
    end
  end

  it "defaults to 4,096 for bind_tcp_listener, which the kernel keeps up to somaxconn" do
    server = HTTPServerThatRecordsListeners.new { |context| context.response.print "ok" }
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    begin
      listener = server.list_of_listeners.first.as(Amber::Server::TCPListener)
      listener.listen_backlog.should eq(4_096)

      somaxconn = ListenBacklogReader.somaxconn
      somaxconn.should_not be_nil, "somaxconn could not be read"
      backlog = ListenBacklogReader.backlog_of_port(address.port)
      backlog.should_not be_nil, "the kernel's listen backlog for port #{address.port} could not be read (netstat or ss)"
      backlog.should eq({4_096, somaxconn.not_nil!}.min)
    ensure
      server.close
    end
  end
end
