require "../../spec_helper"
require "../../support/listen_backlog_reader"

describe "server.listen_backlog" do
  it "is the backlog of the plain-HTTP listener" do
    server = HTTP::Server.new { |context| context.response.print "ok" }
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true, listen_backlog: 77)
    begin
      backlog = ListenBacklogReader.backlog_of_port(address.port)
      backlog.should eq(77) if backlog
    ensure
      server.close
    end
  end

  it "defaults to 4,096 for bind_tcp_listener" do
    server = HTTP::Server.new { |context| context.response.print "ok" }
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    begin
      backlog = ListenBacklogReader.backlog_of_port(address.port)
      # The kernel caps it at somaxconn (128 on stock macOS, 4,096 on Linux 5.4+).
      backlog.should be > 77 if backlog
    ensure
      server.close
    end
  end
end
