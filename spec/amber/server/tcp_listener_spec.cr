require "../../spec_helper"

# Connects a client to *listener*, accepts the connection with *accept_method*
# and returns whether the accepted socket has TCP_NODELAY set.
private def accepted_socket_has_tcp_nodelay?(listener : Amber::Server::TCPListener, &accept : Amber::Server::TCPListener -> TCPSocket) : Bool
  client = TCPSocket.new("127.0.0.1", listener.local_address.port)
  accepted = accept.call(listener)
  begin
    accepted.tcp_nodelay?
  ensure
    accepted.close
    client.close
  end
end

describe Amber::Server::TCPListener do
  it "sets TCP_NODELAY on each socket accept? returns, by default" do
    listener = Amber::Server::TCPListener.new("127.0.0.1", 0)
    begin
      listener.tcp_nodelay?.should be_true
      has_tcp_nodelay = accepted_socket_has_tcp_nodelay?(listener) { |server| server.accept?.should_not be_nil }
      has_tcp_nodelay.should be_true
    ensure
      listener.close
    end
  end

  it "sets TCP_NODELAY on each socket accept returns" do
    listener = Amber::Server::TCPListener.new("127.0.0.1", 0)
    begin
      has_tcp_nodelay = accepted_socket_has_tcp_nodelay?(listener) { |server| server.accept.as(TCPSocket) }
      has_tcp_nodelay.should be_true
    ensure
      listener.close
    end
  end

  it "leaves Nagle on when tcp_nodelay is off" do
    listener = Amber::Server::TCPListener.new("127.0.0.1", 0)
    listener.tcp_nodelay = false
    begin
      has_tcp_nodelay = accepted_socket_has_tcp_nodelay?(listener) { |server| server.accept?.should_not be_nil }
      has_tcp_nodelay.should be_false
    ensure
      listener.close
    end
  end

  it "returns nil from accept? once closed" do
    listener = Amber::Server::TCPListener.new("127.0.0.1", 0)
    listener.close
    listener.accept?.should be_nil
  end

  describe ".open" do
    it "yields a listener on the host and port, returns the block's value and closes the listener" do
      opened = nil
      port = Amber::Server::TCPListener.open("127.0.0.1", 0) do |listener|
        opened = listener
        listener.listen_backlog.should eq Socket::SOMAXCONN.to_u16
        listener.local_address.port
      end
      port.should be > 0
      opened.should_not be_nil
      opened.try(&.closed?).should be_true
    end

    it "listens on every interface when given only a port" do
      Amber::Server::TCPListener.open(0) do |listener|
        listener.local_address.address.should eq "::"
        listener.local_address.port.should be > 0
      end
    end

    context "at the boundary: backlog 65535 (UInt16::MAX)" do
      it "keeps the requested backlog" do
        Amber::Server::TCPListener.open("127.0.0.1", 0, backlog: UInt16::MAX) do |listener|
          listener.listen_backlog.should eq 65_535_u16
        end
      end
    end

    it "takes an Int32 backlog positionally, as TCPServer.open does" do
      backlog = 128
      Amber::Server::TCPListener.open("127.0.0.1", 0, 128) do |listener|
        listener.listen_backlog.should eq 128_u16
      end
      Amber::Server::TCPListener.open("127.0.0.1", 0, backlog) do |listener|
        listener.listen_backlog.should eq 128_u16
      end
      Amber::Server::TCPListener.open(0, backlog, false) do |listener|
        listener.listen_backlog.should eq 128_u16
      end
    end

    context "at the boundary: backlog 0, Int32 65535 and port 0" do
      it "keeps each backlog" do
        {0, 65_535}.each do |backlog|
          Amber::Server::TCPListener.open("127.0.0.1", 0, backlog) do |listener|
            listener.listen_backlog.should eq backlog.to_u16
          end
        end
      end
    end

    context "just past the boundary: backlog -1 and 65536, port -1 and 65536" do
      it "raises ArgumentError with the whole message before binding" do
        {-1, 65_536}.each do |backlog|
          error = expect_raises(ArgumentError) { Amber::Server::TCPListener.open("127.0.0.1", 0, backlog) { } }
          error.message.should eq "TCPListener backlog must be between 0 and 65535, got #{backlog}"
        end
        {-1, 65_536}.each do |port|
          error = expect_raises(ArgumentError) { Amber::Server::TCPListener.open("127.0.0.1", port) { } }
          error.message.should eq "TCPListener port must be between 0 and 65535, got #{port}"
          error.should_not be_a OverflowError
        end
      end
    end

    context "just past the boundary: the block raises" do
      it "closes the listener and lets the error through" do
        opened = nil
        open_and_raise = -> { Amber::Server::TCPListener.open("127.0.0.1", 0) { |listener| opened = listener; raise ArgumentError.new("from the block") } }
        error = expect_raises(ArgumentError) { open_and_raise.call }
        error.message.should eq "from the block"
        opened.should_not be_nil
        opened.try(&.closed?).should be_true
      end
    end
  end

  describe ".new(port)" do
    it "listens on every interface with the default backlog" do
      listener = Amber::Server::TCPListener.new(0)
      begin
        listener.local_address.address.should eq "::"
        listener.listen_backlog.should eq Socket::SOMAXCONN.to_u16
      ensure
        listener.close
      end
    end

    context "at the boundary: backlog 65535 (UInt16::MAX)" do
      it "keeps the requested backlog" do
        listener = Amber::Server::TCPListener.new(0, backlog: UInt16::MAX)
        begin
          listener.listen_backlog.should eq 65_535_u16
        ensure
          listener.close
        end
      end
    end

    it "takes an Int32 backlog positionally, as TCPServer.new(port) does" do
      listener = Amber::Server::TCPListener.new(0, 128)
      begin
        listener.listen_backlog.should eq 128_u16
      ensure
        listener.close
      end
    end

    context "just past the boundary: port 65536 and -1, backlog 65536" do
      it "raises ArgumentError with the whole message before binding" do
        {65_536, -1}.each do |port|
          error = expect_raises(ArgumentError) { Amber::Server::TCPListener.new(port) }
          error.message.should eq "TCPListener port must be between 0 and 65535, got #{port}"
          error.should_not be_a OverflowError
        end
        error = expect_raises(ArgumentError) { Amber::Server::TCPListener.new(0, 65_536) }
        error.message.should eq "TCPListener backlog must be between 0 and 65535, got 65536"
      end
    end
  end
end

describe Amber::Server do
  describe ".bind_tcp_listener" do
    it "serves HTTP on a TCPListener and returns the address it listens on" do
      server = HTTP::Server.new { |context| context.response.print "over the listener" }
      address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
      address.port.should be > 0
      spawn { server.listen }
      begin
        response = HTTP::Client.get("http://127.0.0.1:#{address.port}/")
        response.body.should eq "over the listener"
      ensure
        server.close
      end
    end

    context "at the boundary: port 0 (any free port)" do
      it "binds a free port" do
        server = HTTP::Server.new { |context| context.response.print "ok" }
        begin
          Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true).port.should be > 0
        ensure
          server.close
        end
      end
    end

    context "just past the boundary: port -1 and 65536" do
      it "raises ArgumentError naming server.port before anything binds" do
        server = HTTP::Server.new { |context| context.response.print "ok" }
        {-1, 65_536}.each do |port|
          error = expect_raises(ArgumentError) { Amber::Server.bind_tcp_listener(server, "127.0.0.1", port, false, true) }
          error.message.should eq "server.port must be between 0 and 65535 to bind, got #{port}"
          error.should_not be_a OverflowError
        end
      end
    end
  end
end
