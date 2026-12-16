require "../../spec_helper"
require "../../support/server_closed_transport"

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
          # The server closed its end: the client reads end of stream or a reset.
          peer.read_timeout = 3.seconds
          server_closed_transport?(peer).should be_true
          server.http2_connection_count.should eq 0
          calls.should eq 0_u8
        ensure
          peer.close
          server.close unless server.closed?
        end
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
        # The undecided client's transport was closed by the server.
        waiting.read_timeout = 3.seconds
        server_closed_transport?(waiting).should be_true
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
