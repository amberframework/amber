require "../../spec_helper"
require "../../support/http_server_that_records_listener"
require "../../support/listen_backlog_reader"

describe "server.listen_backlog" do
  it "is the backlog of the plain-HTTP listener" do
    server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
    server.listener.should be_nil
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true, listen_backlog: 77)
    begin
      listener = server.listener
      fail "Expected the bound HTTP listener" unless listener.is_a?(Amber::Server::TCPListener)
      listener.local_address.port.should eq(address.port)
      backlog = ListenBacklogReader.backlog_of(listener)
      backlog.should_not be_nil, "the kernel's listen backlog for port #{address.port} could not be read"
      backlog.should eq(77_u16)
    ensure
      server.close
    end
  end

  it "defaults to 4,096 for bind_tcp_listener, which the kernel keeps up to somaxconn" do
    server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    begin
      listener = server.listener
      fail "Expected the bound HTTP listener" unless listener.is_a?(Amber::Server::TCPListener)
      listener.local_address.port.should eq(address.port)
      listener.listen_backlog.should eq(4_096)

      somaxconn = ListenBacklogReader.somaxconn
      fail "somaxconn could not be read" unless somaxconn
      backlog = ListenBacklogReader.backlog_of(listener)
      backlog.should_not be_nil, "the kernel's listen backlog for port #{address.port} could not be read"
      backlog.should eq({4_096, somaxconn}.min)
    ensure
      server.close
    end
  end
end

describe ListenBacklogReader do
  context "at the boundary: the smallest positive queue" do
    it "reports no queue until listen, then follows changes on the same descriptor" do
      listener = TCPServer.new
      begin
        listener.bind(Socket::IPAddress.new("127.0.0.1", 0))
        descriptor = listener.fd
        ListenBacklogReader.backlog_of(listener).should be_nil
        listener.listen(1)
        listener.fd.should eq(descriptor)
        ListenBacklogReader.backlog_of(listener).should eq(1_u16)
        listener.listen(73)
        listener.fd.should eq(descriptor)
        ListenBacklogReader.backlog_of(listener).should eq(73_u16)
        listener.listen(1)
        listener.fd.should eq(descriptor)
        ListenBacklogReader.backlog_of(listener).should eq(1_u16)
      ensure
        listener.close
      end
    end
  end

  context "at the boundary: the largest configured backlog" do
    it "reports the kernel limit when the maximum request exceeds it" do
      somaxconn = ListenBacklogReader.somaxconn
      fail "somaxconn could not be read" unless somaxconn
      TCPServer.open("127.0.0.1", 0, backlog: 65_535) do |listener|
        ListenBacklogReader.backlog_of(listener).should eq({65_535, somaxconn}.min)
        # A larger cap is outside the range Amber accepts for this setting.
        if 0 < somaxconn < 65_535
          listener.listen(somaxconn)
          ListenBacklogReader.backlog_of(listener).should eq(somaxconn)
          listener.listen(somaxconn + 1)
          ListenBacklogReader.backlog_of(listener).should eq(somaxconn)
        end
      end
    end
  end

  context "just past the boundary: the listener has closed" do
    it "returns nil after close even while another listener is open" do
      listener = TCPServer.new("127.0.0.1", 0, backlog: 73)
      begin
        ListenBacklogReader.backlog_of(listener).should eq(73_u16)
      ensure
        listener.close
      end
      ListenBacklogReader.backlog_of(listener).should be_nil
      TCPServer.open("127.0.0.1", 0, backlog: 77) do |replacement|
        ListenBacklogReader.backlog_of(replacement).should eq(77_u16)
        ListenBacklogReader.backlog_of(listener).should be_nil
      end
    end
  end
end

describe HTTPServerThatRecordsListener do
  it "retains the last successful bind when a closed server refuses another socket" do
    server = HTTPServerThatRecordsListener.new(&.response.print("ok"))
    server.listener.should be_nil
    begin
      first = TCPServer.new("127.0.0.1", 0, backlog: 1)
      server.bind(first)
      server.listener.should be(first)
      second = TCPServer.new("127.0.0.1", 0, backlog: 73)
      server.bind(second)
      server.listener.should be(second)
    ensure
      server.close
    end
    ListenBacklogReader.backlog_of(second).should be_nil
    TCPServer.open("127.0.0.1", 0, backlog: 77) do |refused|
      error = expect_raises(Exception, "Can't add socket to closed server") { server.bind(refused) }
      error.message.should eq("Can't add socket to closed server")
      server.listener.should be(second)
      ListenBacklogReader.backlog_of(refused).should eq(77_u16)
    end
  end
end
