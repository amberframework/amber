require "../../spec_helper"

# Observes the real preface loop on a TCP connection. The second read
# requests exactly the 23 bytes left after the initial P was consumed.
private class ObservedPrefaceSocket < TCPSocket
  getter waiting : Channel(Nil) = Channel(Nil).new(1)
  @read_first_byte = false

  # Signals entry into the read for the remainder of the preface.
  def read(slice : Bytes) : Int32
    if @read_first_byte && slice.size == 23
      @waiting.send(nil)
    end
    count = super
    @read_first_byte = count == 1 && slice[0] == 'P'.ord
    count
  end
end

# Admits an instrumented TCP socket through the server's normal dispatch.
private class ServerWithObservedPreface < Amber::HTTP2::DualProtocolServer
  # Takes the slot normally reserved by ListenerWithConnectionLimit.
  def accept_observed(socket : ObservedPrefaceSocket) : Nil
    limit = connection_limit || raise "Expected a connection limit"
    raise "Expected a free connection slot" unless limit.take_slot
    dispatch(socket)
  end
end

# A listener can reserve a slot before a client connects. Count only
# accepted connections, plus the reaper's own registrations when enabled.
private def await_protocol_clients(server : Amber::HTTP2::DualProtocolServer,
                                   limit : Amber::Server::ConnectionLimit, count : UInt8) : Nil
  reaper = server.reaper
  200_u8.times do
    return if limit.open_connection_count == count && (!reaper || reaper.connection_count == count)
    sleep 10.milliseconds
  end
  limit.open_connection_count.should eq count
  reaper.connection_count.should eq count if reaper
end

describe Amber::HTTP2::DualProtocolServer do
  describe ".new" do
    it "creates a reaper for the framework defaults" do
      server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new)
      begin
        server.reaper.should_not be_nil
        server.closed?.should be_false
      ensure
        server.close
      end
    end

    context "at the boundary: only one request head timeout" do
      it "enables a reaper for the first configured second" do
        timeouts = Amber::Server::ConnectionTimeouts.from_seconds(0, 1)
        server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new, timeouts: timeouts)
        begin
          server.reaper.should_not be_nil
        ensure
          server.close
        end
      end
    end

    context "just past the boundary: the last timeout is turned off" do
      it "omits the reaper when the same timeout is zero" do
        timeouts = Amber::Server::ConnectionTimeouts.from_seconds(0, 0)
        server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new, timeouts: timeouts)
        begin
          server.reaper.should be_nil
        ensure
          server.close
        end
      end
    end
  end

  describe "#close" do
    it "closes the listener after a successful bind without a client" do
      server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new)
      listener = TCPServer.new("127.0.0.1", 0)
      begin
        server.bind(listener)
        listener.closed?.should be_false
        server.close
        listener.closed?.should be_true
        server.closed?.should be_true
      ensure
        listener.close
        server.close unless server.closed?
      end
    end

    context "at the boundary: the first close before any bind" do
      it "stops a server with no listening sockets" do
        server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new)
        server.closed?.should be_false
        server.close
        server.closed?.should be_true
        server.http2_connection_count.should eq 0
      end
    end

    context "just past the boundary: a second close" do
      it "reports the exact closed-server error and stays closed" do
        server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new)
        server.close
        error = expect_raises(Exception, "Can't close server, it's already closed") { server.close }
        error.message.should eq "Can't close server, it's already closed"
        server.closed?.should be_true
        server.http2_connection_count.should eq 0
      end
    end
  end
end

describe "HTTP/1 and HTTP/2 protocol selection during shutdown" do
  {false, true}.each do |deadlines|
    timeouts = deadlines ? Amber::Server::ConnectionTimeouts.new(request_head: 1.hour) : Amber::Server::ConnectionTimeouts.new

    {"", "P"}.each do |prefix|
      it "releases an undecided connection at prefix length #{prefix.bytesize} (deadlines: #{deadlines})" do
        limit = Amber::Server::ConnectionLimit.new(1)
        handler = HTTP::LogHandler.new
        calls = 0_u8
        handler.next = ->(_context : HTTP::Server::Context) : Nil { calls += 1_u8 }
        server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new,
          connection_limit: limit, timeouts: timeouts)
        address = server.bind_tcp("127.0.0.1", 0)
        await_protocol_clients(server, limit, 0_u8)
        spawn(name: "undecided protocol listener") { server.listen }
        peer = TCPSocket.new("127.0.0.1", address.port)
        begin
          unless prefix.empty?
            peer << prefix
            peer.flush
          end
          await_protocol_clients(server, limit, 1_u8)
          server.http2_connection_count.should eq 0
          calls.should eq 0_u8
          server.close
          await_protocol_clients(server, limit, 0_u8)
          peer.closed?.should be_false
          server.http2_connection_count.should eq 0
          calls.should eq 0_u8
        ensure
          peer.close
          server.close unless server.closed?
        end
      end
    end

    it "stops the second preface read after consuming P (deadlines: #{deadlines})" do
      limit = Amber::Server::ConnectionLimit.new(1)
      calls = 0_u8
      handler = HTTP::LogHandler.new
      handler.next = ->(_context : HTTP::Server::Context) : Nil { calls += 1_u8 }
      server = ServerWithObservedPreface.new(handler, Amber::Configuration::HTTP2Config.new,
        connection_limit: limit, timeouts: timeouts)
      pending = server.@pending_protocol_reads
      listener = TCPServer.new("127.0.0.1", 0)
      input = ObservedPrefaceSocket.new("127.0.0.1", listener.local_address.port)
      peer = listener.accept
      begin
        await_protocol_clients(server, limit, 0_u8)
        pending.size.should eq 0_u32
        server.accept_observed(input)
        peer << "P"
        peer.flush
        select
        when input.waiting.receive
        when timeout(3.seconds)
          fail "Expected the read for the 23 remaining preface bytes"
        end
        pending.size.should eq 1_u32
        await_protocol_clients(server, limit, 1_u8)
        input.closed?.should be_false
        server.http2_connection_count.should eq 0
        calls.should eq 0_u8
        server.close
        await_protocol_clients(server, limit, 0_u8)
        pending.size.should eq 0_u32
        input.closed?.should be_true
        peer.closed?.should be_false
        server.http2_connection_count.should eq 0
        calls.should eq 0_u8
      ensure
        server.close unless server.closed?
        input.close
        peer.close
        listener.close
      end
    end

    it "hands a selected request to its handler before the listener closes (deadlines: #{deadlines})" do
      limit = Amber::Server::ConnectionLimit.new(2)
      entered = Channel(Nil).new
      finish = Channel(Nil).new
      handler = HTTP::LogHandler.new
      calls = 0_u8
      handler.next = ->(context : HTTP::Server::Context) : Nil do
        calls += 1_u8
        entered.close
        finish.receive?
        context.response.print "finished"
      end
      server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new,
        connection_limit: limit, timeouts: timeouts)
      address = server.bind_tcp("127.0.0.1", 0)
      await_protocol_clients(server, limit, 0_u8)
      spawn(name: "mixed HTTP/1 listener") { server.listen }
      active = TCPSocket.new("127.0.0.1", address.port)
      active.read_timeout = 5.seconds
      waiting = TCPSocket.new("127.0.0.1", address.port)
      begin
        active << "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
        active.flush
        select
        when entered.receive?
        when timeout(3.seconds)
          fail "The selected handler did not start"
        end
        await_protocol_clients(server, limit, 2_u8)
        server.close
        await_protocol_clients(server, limit, 1_u8)
        waiting.closed?.should be_false
        finish.close
        reply = HTTP::Client::Response.from_io(active)
        reply.status_code.should eq 200
        reply.body.should eq "finished"
        await_protocol_clients(server, limit, 0_u8)
        calls.should eq 1_u8
      ensure
        finish.close
        waiting.close
        active.close
        server.close unless server.closed?
      end
    end
  end
end
