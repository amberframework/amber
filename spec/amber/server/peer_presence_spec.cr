require "../../spec_helper"

# A connected pair of TCP sockets on loopback: the server's accepted end
# and the client's end.
private def with_tcp_pair(&)
  server = TCPServer.new("127.0.0.1", 0)
  client_socket = TCPSocket.new("127.0.0.1", server.local_address.port)
  accepted_socket = server.accept
  begin
    yield accepted_socket, client_socket
  ensure
    client_socket.close unless client_socket.closed?
    accepted_socket.close unless accepted_socket.closed?
    server.close
  end
end

# Waits up to *time_limit* for the block to return true.
private def eventually?(time_limit : Time::Span = 2.seconds, & : -> Bool) : Bool
  deadline = Time.instant + time_limit
  until yield
    return false if Time.instant >= deadline
    sleep 10.milliseconds
  end
  true
end

private def timeouts_for_presence_spec : Amber::Server::ConnectionTimeouts
  Amber::Server::ConnectionTimeouts.new(keep_alive: 30.seconds, request_head: 10.seconds,
    request_body: 10.seconds, write: 10.seconds)
end

# Serves *handler* with Amber's server with connection timeouts (the HTTP/1.1
# processor with deadlines, and h2c) for the block, which gets the port.
private def serving_with_timeouts(handler : HTTP::Handler, &)
  http2_settings = Amber::Configuration::HTTP2Config.new
  http2_settings.serves_h2c = true
  server = Amber::Server::HTTPServerWithConnectionLimits.new(handler, http2_settings, nil, timeouts_for_presence_spec)
  address = server.bind_tcp("127.0.0.1", 0)
  spawn(name: "peer presence spec server") { server.listen }
  begin
    yield address.port
  ensure
    server.close unless server.closed?
  end
end

# Holds each request until its client has gone, then reports what it saw:
# whether the request carried a presence, and how long the wait took.
private class HoldUntilPeerGone
  include HTTP::Handler

  getter report_channel = Channel({Bool, Time::Span}).new(4)
  getter arrival_channel = Channel(Nil).new(4)

  def call(context : HTTP::Server::Context) : Nil
    arrival_channel.send(nil)
    peer_presence = context.request.peer_presence
    unless peer_presence
      report_channel.send({false, Time::Span.zero})
      return
    end
    started_at = Time.instant
    peer_presence.watch(20.milliseconds) do |gone_signal|
      select
      when gone_signal.receive?
        report_channel.send({true, Time.instant - started_at})
      when timeout(5.seconds)
        report_channel.send({true, 5.seconds})
      end
    end
    context.response.print "late"
  end
end

# The kernel numbering of every TCP state (Linux `include/net/tcp_states.h`,
# macOS `netinet/tcp_fsm.h`): only the closing and closed states mean the
# client has gone.
{% if flag?(:linux) %}
  private LIST_OF_ENDED_STATES_FOR_SPEC   = {4_u8, 5_u8, 6_u8, 7_u8, 8_u8, 9_u8, 11_u8}
  private LIST_OF_PRESENT_STATES_FOR_SPEC = {1_u8, 2_u8, 3_u8, 10_u8, 12_u8, 0_u8, 13_u8, 255_u8}
  private CLOSE_WAIT_STATE_FOR_SPEC       = 8_u8
{% else %}
  private LIST_OF_ENDED_STATES_FOR_SPEC   = {0_u8, 5_u8, 6_u8, 7_u8, 8_u8, 9_u8, 10_u8}
  private LIST_OF_PRESENT_STATES_FOR_SPEC = {1_u8, 2_u8, 3_u8, 4_u8, 11_u8, 255_u8}
  private CLOSE_WAIT_STATE_FOR_SPEC       = 5_u8
{% end %}
# SYN_RECV, the state a TCP Fast Open accept can return, on both platforms.
private SYN_RECEIVED_STATE_FOR_SPEC = 3_u8

describe Amber::Server::PeerPresence do
  describe "#gone?" do
    it "is false while the client's connection is open" do
      with_tcp_pair do |accepted_socket, _client_socket|
        Amber::Server::PeerPresence.new(accepted_socket).gone?.should be_false
      end
    end

    it "is true once the client closes, even with its bytes still unread" do
      with_tcp_pair do |accepted_socket, client_socket|
        peer_presence = Amber::Server::PeerPresence.new(accepted_socket)
        # A pipelined request the server never read, then the client's FIN:
        # a MSG_PEEK probe sees bytes and calls the client present; the TCP
        # state (CLOSE_WAIT) says it has gone.
        client_socket.write("GET /next HTTP/1.1\r\nHost: x\r\n\r\n".to_slice)
        client_socket.flush
        client_socket.close
        eventually? { peer_presence.gone? }.should be_true
      end
    end

    it "is true once the client resets the connection" do
      with_tcp_pair do |accepted_socket, client_socket|
        peer_presence = Amber::Server::PeerPresence.new(accepted_socket)
        client_socket.linger = 0
        client_socket.close
        eventually? { peer_presence.gone? }.should be_true
      end
    end

    it "is true once the server has closed the socket itself" do
      with_tcp_pair do |accepted_socket, _client_socket|
        peer_presence = Amber::Server::PeerPresence.new(accepted_socket)
        accepted_socket.close
        peer_presence.gone?.should be_true
      end
    end

    it "is true once the client half-closes, and false then when half-closes do not count" do
      with_tcp_pair do |accepted_socket, client_socket|
        peer_presence = Amber::Server::PeerPresence.new(accepted_socket)
        # The client shuts its writing side and still waits for the answer.
        client_socket.close_write
        eventually? { peer_presence.gone? }.should be_true
        peer_presence.gone?(counts_half_close_as_gone: false).should be_false
      end
    end

    it "is false for a socket that is not TCP, whose state it cannot read" do
      left, right = UNIXSocket.pair
      begin
        peer_presence = Amber::Server::PeerPresence.new(left)
        right.close
        sleep 20.milliseconds
        peer_presence.gone?.should be_false
      ensure
        left.close
      end
    end
  end

  describe ".tcp_state_means_ended?" do
    it "is true for each closing or closed state on this platform" do
      LIST_OF_ENDED_STATES_FOR_SPEC.each do |state|
        Amber::Server::PeerPresence.tcp_state_means_ended?(state).should be_true
      end
    end

    it "is false for every other state, SYN_RECV (a TCP Fast Open accept) included" do
      LIST_OF_PRESENT_STATES_FOR_SPEC.each do |state|
        Amber::Server::PeerPresence.tcp_state_means_ended?(state).should be_false
      end
      Amber::Server::PeerPresence.tcp_state_means_ended?(SYN_RECEIVED_STATE_FOR_SPEC).should be_false
    end

    it "reads CLOSE_WAIT (the client half-closed, or closed) as present when half-closes do not count" do
      Amber::Server::PeerPresence.tcp_state_means_ended?(CLOSE_WAIT_STATE_FOR_SPEC).should be_true
      Amber::Server::PeerPresence.tcp_state_means_ended?(CLOSE_WAIT_STATE_FOR_SPEC, counts_half_close_as_gone: false).should be_false
      (LIST_OF_ENDED_STATES_FOR_SPEC.to_a - [CLOSE_WAIT_STATE_FOR_SPEC]).each do |state|
        Amber::Server::PeerPresence.tcp_state_means_ended?(state, counts_half_close_as_gone: false).should be_true
      end
    end
  end

  describe ".tcp_state_of" do
    it "reads the ESTABLISHED state of an open connection on this platform" do
      with_tcp_pair do |accepted_socket, _client_socket|
        {% if flag?(:linux) || flag?(:darwin) %}
          Amber::Server::PeerPresence.tcp_state_of(accepted_socket).should eq Amber::Server::PeerPresence::TCP_ESTABLISHED_STATE
        {% else %}
          Amber::Server::PeerPresence.tcp_state_of(accepted_socket).should be_nil
        {% end %}
      end
    end
  end

  describe "#watch" do
    it "closes its signal once the client has gone, and returns the block's value" do
      with_tcp_pair do |accepted_socket, client_socket|
        peer_presence = Amber::Server::PeerPresence.new(accepted_socket)
        value = peer_presence.watch(20.milliseconds) do |gone_signal|
          spawn { sleep 50.milliseconds; client_socket.close }
          select
          when gone_signal.receive?
            gone_signal.closed?
          when timeout(2.seconds)
            false
          end
        end
        value.should be_true
      end
    end

    it "leaves its signal open for a half-closed client when half-closes do not count" do
      with_tcp_pair do |accepted_socket, client_socket|
        peer_presence = Amber::Server::PeerPresence.new(accepted_socket)
        client_socket.close_write
        signal = peer_presence.watch(10.milliseconds, counts_half_close_as_gone: false) do |gone_signal|
          sleep 100.milliseconds
          gone_signal
        end
        signal.closed?.should be_false
        # The answer still reaches the client that waited for it.
        accepted_socket.write("answer".to_slice)
        accepted_socket.flush
        answer = Bytes.new(6)
        client_socket.read_fully(answer)
        String.new(answer).should eq "answer"
      end
    end

    it "polls every 250 ms by default" do
      Amber::Server::PeerPresence::DEFAULT_POLL_INTERVAL.should eq 250.milliseconds
    end

    # Margins: `watch` looks first one poll interval after it starts, and a
    # timeout never ends early, so a client that has already gone is not
    # reported at any moment before DEFAULT_POLL_INTERVAL (checked every
    # 10 ms until then, timed from before `watch` starts its poll); it must
    # be reported within DEFAULT_POLL_INTERVAL plus 2 s, for a loaded runner.
    it "without an interval, reports a client gone before it started only at its first poll, one default interval in" do
      with_tcp_pair do |accepted_socket, client_socket|
        client_socket.close
        eventually? { Amber::Server::PeerPresence.tcp_connection_ended?(accepted_socket) }.should be_true
        peer_presence = Amber::Server::PeerPresence.new(accepted_socket)
        peer_presence.gone?.should be_true
        started = Time.instant
        reported = peer_presence.watch do |gone_signal|
          loop do
            closed = gone_signal.closed?
            # Read after closed?, so a report seen here came before this instant.
            break unless Time.instant - started < Amber::Server::PeerPresence::DEFAULT_POLL_INTERVAL
            closed.should be_false
            sleep 10.milliseconds
          end
          select
          when gone_signal.receive?
            true
          when timeout(Amber::Server::PeerPresence::DEFAULT_POLL_INTERVAL + 2.seconds)
            false
          end
        end
        reported.should be_true
      end
    end

    it "leaves its signal open while the client stays" do
      with_tcp_pair do |accepted_socket, _client_socket|
        peer_presence = Amber::Server::PeerPresence.new(accepted_socket)
        signal = peer_presence.watch(10.milliseconds) do |gone_signal|
          sleep 100.milliseconds
          gone_signal
        end
        signal.closed?.should be_false
      end
    end
  end

  describe "on Amber's server" do
    it "tells an HTTP/1.1 handler at once that its client closed while it waited" do
      handler = HoldUntilPeerGone.new
      serving_with_timeouts(handler) do |port|
        client_socket = TCPSocket.new("127.0.0.1", port)
        client_socket.write("GET /held HTTP/1.1\r\nHost: localhost\r\n\r\n".to_slice)
        client_socket.flush
        handler.arrival_channel.receive
        client_socket.close
        has_presence, waited = handler.report_channel.receive
        has_presence.should be_true
        waited.should be < 2.seconds
      end
    end

    it "tells an HTTP/2 handler at once that its client reset the stream" do
      handler = HoldUntilPeerGone.new
      serving_with_timeouts(handler) do |port|
        client = Amber::HTTP2::Client.new("127.0.0.1", port, h2c: true)
        abandon = Channel(Nil).new
        spawn do
          handler.arrival_channel.receive
          abandon.close
        end
        expect_raises(Amber::HTTP2::Client::AbandonedError, "GET /held was abandoned by its caller") do
          client.exec(HTTP::Request.new("GET", "/held"), abandon: abandon)
        end
        has_presence, waited = handler.report_channel.receive
        has_presence.should be_true
        waited.should be < 2.seconds
        client.close
      end
    end
  end
end
