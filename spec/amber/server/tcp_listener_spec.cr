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

    context "just past the boundary: port 65536" do
      it "raises OverflowError before binding" do
        error = expect_raises(OverflowError) { Amber::Server::TCPListener.new(65_536) }
        error.message.should eq "Arithmetic overflow"
        error.message.should_not be_nil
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
  end
end
