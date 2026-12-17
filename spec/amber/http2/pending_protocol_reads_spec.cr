require "../../spec_helper"
require "../../support/observed_request_socket"
require "../../support/server_closed_transport"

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

private def await_shutdown_signal(event : Channel(Nil), failure : String) : Nil
  select
  when event.receive?
  when timeout(2.seconds)
    fail failure
  end
end

private def await_detection_count(server : Amber::HTTP2::DualProtocolServer, count : UInt32) : Nil
  200_u8.times do
    return if server.@pending_protocol_reads.size == count
    sleep 10.milliseconds
  end
  server.@pending_protocol_reads.size.should eq count
end

# The registry `DualProtocolServer` keeps of transports still choosing a
# protocol (decision 0068). These examples read its count, which exists
# only with the registry; spec/amber/http2/protocol_shutdown_spec.cr checks
# the same transitions through the public server alone.
describe "Amber::HTTP2::PendingProtocolReads" do
  it "refuses another detection before reading a byte once closed" do
    server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new)
    pending = server.@pending_protocol_reads
    pending.size.should eq 0_u32
    server.close
    # GET can be recognized by peeking. A lone P would require a read
    # and makes an attempted selection visible in the stream position.
    {"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n", "P"}.each do |raw|
      input = IO::Memory.new(raw)
      error = expect_raises(IO::Error, "HTTP protocol selection has stopped") do
        pending.detect(input, true, 1.second)
      end
      error.message.should eq "HTTP protocol selection has stopped"
      input.pos.should eq 0
      pending.size.should eq 0_u32
    end
  end

  it "keeps a pending read registered across close and refuses its buffered result" do
    server = Amber::HTTP2::DualProtocolServer.new(HTTP::LogHandler.new, Amber::Configuration::HTTP2Config.new)
    pending = server.@pending_protocol_reads
    listener = TCPServer.new("127.0.0.1", 0)
    input = ObservedRequestSocket.new("127.0.0.1", listener.local_address.port)
    peer = listener.accept? || raise "Expected a loopback connection"
    input.observe_next_head(true)
    done = Channel(Nil).new
    error_message = nil
    pending.size.should eq 0_u32
    spawn(name: "buffered protocol selection") do
      pending.detect(input, true, 1.second)
    rescue error : IO::Error
      error_message = error.message
    ensure
      done.close
    end
    begin
      peer << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
      peer.flush
      await_shutdown_signal(input.reached, "Protocol selection did not peek at the request")
      pending.size.should eq 1_u32
      callbacks = 0_u8
      pending.close do |endpoint|
        callbacks += 1_u8
        endpoint.same?(input).should be_true
        # A callback may inspect the registry without taking a nested lock.
        pending.size.should eq 1_u32
      end
      pending.close { callbacks += 1_u8 }
      callbacks.should eq 1_u8
      pending.size.should eq 1_u32
      input.resume.close
      await_shutdown_signal(done, "The released protocol reader did not finish")
      error_message.should eq "HTTP protocol selection has stopped"
      pending.size.should eq 0_u32
    ensure
      input.resume.close
      peer.close
      input.close
      listener.close
      server.close
      await_shutdown_signal(done, "Protocol selection did not exit after cleanup")
    end
  end

  it "releases all initial waits without a connection limit or a reaper" do
    handler = HTTP::LogHandler.new
    calls = 0_u8
    handler.next = ->(_context : HTTP::Server::Context) : Nil { calls += 1_u8 }
    server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new,
      timeouts: Amber::Server::ConnectionTimeouts.new)
    address = server.bind_tcp("127.0.0.1", 0)
    await_detection_count(server, 0_u32)
    server.reaper.should be_nil
    spawn(name: "unlimited protocol reader") { server.listen }
    first = TCPSocket.new("127.0.0.1", address.port)
    second = TCPSocket.new("127.0.0.1", address.port)
    first.read_timeout = 3.seconds
    second.read_timeout = 3.seconds
    begin
      await_detection_count(server, 2_u32)
      server.close
      await_detection_count(server, 0_u32)
      first.read_byte.should be_nil
      second.read_byte.should be_nil
      calls.should eq 0_u8
    ensure
      first.close
      second.close
      server.close unless server.closed?
    end
  end

  {false, true}.each do |deadlines|
    timeouts = deadlines ? Amber::Server::ConnectionTimeouts.new(request_head: 1.hour) : Amber::Server::ConnectionTimeouts.new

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
        # The closed transport reaches the remote end as end of stream or a reset.
        peer.read_timeout = 3.seconds
        server_closed_transport?(peer).should be_true
        server.http2_connection_count.should eq 0
        calls.should eq 0_u8
      ensure
        server.close unless server.closed?
        input.close
        peer.close
        listener.close
      end
    end
  end
end
