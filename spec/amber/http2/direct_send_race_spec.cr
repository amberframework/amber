require "../../spec_helper"
require "../../support/http2_test_client"

# A WebSocket over HTTP/2 whose messages leave by the direct send
# (`ServeConnection#send_frame_directly`), which gives up the right to write
# without the connection's lock, raced against every sender that queues
# frames in the core meanwhile: other streams' responses, the WINDOW_UPDATEs
# the server owes for the client's tunnel messages, and PING
# acknowledgments. Every frame must reach the client, the tunnel's messages
# in order.
#
# The release is safe by a store-then-load handshake on two sequentially
# consistent atomics (see `ServeConnection#take_right_to_write`). The gated
# example below proves a frame queued while a direct sender holds the right
# is written by that sender's release. Each race first lets the tunnel's
# sender send one message on an idle connection, which goes out directly,
# and starts the other senders once the client has read it, so every race
# takes the direct path at least once however the fibers are scheduled.
# The parallel examples run the connection on four threads to exercise
# delivery and teardown across threads. They do not guard the release's
# ordering: no spec can force the one interleaving in which reversing its
# two operations loses a wakeup (0 of 200 runs caught that reversal). The
# ordering comments at both atomic sites are what guard it.
#
# Nothing here reopens `ServeConnection`: the server's socket is wrapped,
# and a direct send is recognized by its first socket write, the DATA
# frame header and the WebSocket header alone (the queued path writes whole
# frames).

# The parallel examples wait up to 150 s for their block to return (its own
# longest wait is the 60 s tunnel response), so the file allows 180 s per
# example: the block's named failure comes before the deadline.
ExampleDeadline.allow(180.seconds, __FILE__)

private alias H2 = ::Mica::HTTP2

module DirectSendRaceSpec
  TUNNEL_MESSAGE_COUNT =  3_000
  CLIENT_MESSAGE_COUNT =    400
  GET_COUNT            =     60
  PING_COUNT           =    300
  GET_BODY_BYTESIZE    = 20_000
  # Rounds of the parallel answer-against-PING race.
  PARALLEL_ROUND_COUNT = 300
  # The answer the "/answer" tunnel sends for each client message.
  ANSWER_BYTESIZE = 36

  # What each "/answer" tunnel's sends raised, in order.
  class_getter answer_errors = Channel(Exception).new(16)
  # Lets an answer fiber whose send raised try its next send.
  class_getter later_send_allowed = Channel(Nil).new(1)
  # Lets the handler of "/hold" finish.
  class_getter held_request_release = Channel(Nil).new(1)
  # Lets a "/race" tunnel's sender send its first message.
  class_getter race_sender_release = Channel(Nil).new(1)
  # Where the "/race" handler reports how it ended: "finished", or what went
  # wrong (its sender raised, or never finished within 10 s of the client's
  # end). Each race example installs its own channel before it opens its
  # tunnel, and the handler takes the one installed when its request
  # arrives, so a late report from an earlier example's handler goes to
  # that example's channel.
  class_property race_handler_outcomes = Channel(String).new(1)

  # Four threads for the parallel examples, made once. Execution contexts
  # arrived in Crystal 1.22; on the lowest Crystal shard.yml declares, the
  # parallel examples are left out, as the slot fuzz specs are.
  {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
    class_getter parallel_context : Fiber::ExecutionContext::Parallel do
      Fiber::ExecutionContext::Parallel.new("direct-send-race", 4)
    end
  {% end %}

  # The size of the server's tunnel message number *index*: mostly small,
  # every fifth past one DATA frame, so some messages wait for flow control
  # and take the buffered path between direct ones.
  def self.tunnel_message_bytesize(index : Int32) : Int32
    index % 5 == 4 ? 17_000 : 36 + index % 200
  end

  # Serves:
  # - "/race": a tunnel that sends `TUNNEL_MESSAGE_COUNT` numbered binary
  #   messages from a fiber of its own, once `race_sender_release` signals,
  #   while its handler reads what the client sends;
  # - "/answer": a tunnel that answers each client message with one binary
  #   message of `ANSWER_BYTESIZE` bytes, sent from a fiber of its own;
  # - "/hold": a GET whose handler waits for `held_request_release`;
  # - any other GET: `GET_BODY_BYTESIZE` bytes.
  class Handler
    include HTTP::Handler

    def call(context : HTTP::Server::Context)
      request = context.request
      response = context.response
      unless request.opens_websocket_over_http2?
        DirectSendRaceSpec.held_request_release.receive if request.path == "/hold"
        response.write(Bytes.new(GET_BODY_BYTESIZE, 'b'.ord.to_u8))
        return
      end
      response.status = :ok
      if request.path == "/answer"
        answer_each_message(context)
      else
        send_numbered_messages(context)
      end
    end

    private def send_numbered_messages(context : HTTP::Server::Context) : Nil
      outcomes = DirectSendRaceSpec.race_handler_outcomes
      context.response.upgrade do |io|
        protocol = Amber::WebSockets::BoundedProtocol.new(io, 1_048_576, sync_close: false)
        sender_done = Channel(Exception?).new(1)
        spawn(name: "direct send race sender") do
          select
          when DirectSendRaceSpec.race_sender_release.receive
          when timeout(10.seconds)
            raise "the spec never released the tunnel's sender"
          end
          TUNNEL_MESSAGE_COUNT.times do |index|
            message = Bytes.new(DirectSendRaceSpec.tunnel_message_bytesize(index), 'm'.ord.to_u8)
            IO::ByteFormat::BigEndian.encode(index.to_u32, message)
            protocol.send(message, HTTP::WebSocket::Protocol::Opcode::BINARY)
          end
          sender_done.send(nil)
        rescue error
          sender_done.send(error)
        end
        buffer = Bytes.new(4_096)
        begin
          loop { protocol.receive(buffer) }
        rescue IO::EOFError
          # The client ended its side.
        end
        error = select
        when sent = sender_done.receive
          sent
        when timeout(10.seconds)
          Exception.new("timed out waiting for the tunnel's sender to finish its messages")
        end
        outcomes.send(error ? "#{error.class}: #{error.message}" : "finished")
        raise error if error
      end
    end

    # Answers each client message from a fiber of its own while the handler
    # goes back to reading. A send that raises is recorded in
    # `answer_errors`; once `later_send_allowed` signals, the next send is
    # tried and what it raises is recorded too.
    private def answer_each_message(context : HTTP::Server::Context) : Nil
      context.response.upgrade do |io|
        protocol = Amber::WebSockets::BoundedProtocol.new(io, 1_048_576, sync_close: false)
        buffer = Bytes.new(4_096)
        begin
          loop do
            protocol.receive(buffer)
            spawn(name: "direct send race answer") do
              begin
                protocol.send(Bytes.new(ANSWER_BYTESIZE, 0x61_u8), HTTP::WebSocket::Protocol::Opcode::BINARY)
              rescue error
                DirectSendRaceSpec.answer_errors.send(error)
                select
                when DirectSendRaceSpec.later_send_allowed.receive
                when timeout(10.seconds)
                  next
                end
                begin
                  protocol.send(Bytes.new(ANSWER_BYTESIZE, 0x61_u8), HTTP::WebSocket::Protocol::Opcode::BINARY)
                rescue later_error
                  DirectSendRaceSpec.answer_errors.send(later_error)
                end
              end
            end
          end
        rescue IO::Error
          # The client ended its side, or the connection closed.
        end
      end
    end
  end

  # A server socket that counts the writes a direct send starts with: the
  # DATA frame header and a binary WebSocket frame header, whose payload
  # comes in the next write. Subclasses change how a write behaves.
  class ObservedSocket < IO
    @direct_send_count = Atomic(Int32).new(0)
    @first_direct_send_bytesize = Atomic(Int32).new(0)

    def initialize(@socket : TCPSocket)
    end

    def direct_send_count : Int32
      @direct_send_count.get
    end

    # The DATA frame payload size the first direct send declared (the
    # WebSocket frame's header and payload); 0 before any direct send.
    def first_direct_send_bytesize : Int32
      @first_direct_send_bytesize.get
    end

    def read(slice : Bytes) : Int32
      @socket.read(slice)
    end

    def write(slice : Bytes) : Nil
      if DirectSendRaceSpec.starts_direct_send?(slice)
        @first_direct_send_bytesize.compare_and_set(0, DirectSendRaceSpec.declared_data_bytesize(slice))
        @direct_send_count.add(1)
      end
      @socket.write(slice)
    end

    def flush : Nil
      @socket.flush
    end

    def close : Nil
      @socket.close
    end

    def closed? : Bool
      @socket.closed?
    end
  end

  # Lets the other fibers run before every write, so a direct sender holds
  # the right to write while the reader and the other streams queue frames.
  class YieldingSocket < ObservedSocket
    def write(slice : Bytes) : Nil
      Fiber.yield
      super
    end
  end

  # Holds its next write, once `#hold_next_write` was called, after telling
  # `#write_held`, until `#release_held_write`; the held write then goes
  # out, or raises `IO::Error` when released with *fails*.
  class GatedSocket < ObservedSocket
    getter write_held = Channel(Bytes).new(1)
    @is_holding_next_write = Atomic(Bool).new(false)
    @write_released = Channel(Bool).new(1)

    def hold_next_write : Nil
      @is_holding_next_write.set(true)
    end

    def release_held_write(fails : Bool = false) : Nil
      @write_released.send(fails)
    end

    def write(slice : Bytes) : Nil
      if @is_holding_next_write.swap(false)
        @write_held.send(slice.dup)
        raise IO::Error.new("the held write failed") if @write_released.receive
      end
      super
    end
  end

  # Returns true when *slice* is the first write of a direct send.
  def self.starts_direct_send?(slice : Bytes) : Bool
    return false unless slice.size.in?(11, 13, 19)
    return false unless slice[3] == H2::FrameType::Data.value && slice[9] == 0x82_u8
    declared_data_bytesize(slice) > slice.size - H2::FRAME_HEADER_SIZE
  end

  # The payload size the frame header at the start of *slice* declares.
  def self.declared_data_bytesize(slice : Bytes) : Int32
    (slice[0].to_i << 16) | (slice[1].to_i << 8) | slice[2].to_i
  end

  # Serves each connection to a loopback port with a bare `ServeConnection`
  # of `Handler` over the socket the block *wrap* makes, for the block,
  # which gets the port and a channel of each accepted socket and
  # connection; each connection's `#perform` signals *performed* when it
  # returns.
  def self.serving(wrap : TCPSocket -> ObservedSocket, inline_serve_limit : Time::Span = Amber::HTTP2::ServeConnection::INLINE_SERVE_LIMIT,
                   performed : Channel(Nil)? = nil, &)
    listener = TCPServer.new("127.0.0.1", 0)
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    handler = Handler.new
    accepted = Channel({ObservedSocket, Amber::HTTP2::ServeConnection}).new(16)
    spawn(name: "direct send race listener") do
      while socket = listener.accept?
        server_socket = wrap.call(socket)
        connection = Amber::HTTP2::ServeConnection.new(server_socket, handler, policy, inline_serve_limit: inline_serve_limit)
        accepted.send({server_socket, connection})
        spawn(name: "direct send race connection") do
          connection.perform
          performed.try &.send(nil)
        end
      end
    end
    begin
      yield listener.local_address.port, accepted
    ensure
      listener.close
    end
  end

  {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
    # Runs the block in `parallel_context`, so the fibers it starts run on
    # four threads, and raises what the block raised.
    def self.in_parallel_context(&block : ->) : Nil
      finished = Channel(Exception?).new(1)
      parallel_context.spawn(name: "direct send race parallel") do
        block.call
        finished.send(nil)
      rescue error
        finished.send(error)
      end
      if error = SpecSignal.receive_or_fail(finished, "the example's block in the parallel context to return", 150.seconds)
        raise error
      end
    end
  {% end %}

  # Returns the numbers of the binary WebSocket frames in *bytes*, checking
  # each frame's size.
  def self.list_of_message_numbers(bytes : Bytes) : Array(Int32)
    list_of_numbers = [] of Int32
    offset = 0
    while offset < bytes.size
      bytes[offset].should eq 0x82_u8
      length = bytes[offset + 1].to_i
      offset += 2
      if length == 126
        length = IO::ByteFormat::BigEndian.decode(UInt16, bytes[offset, 2]).to_i
        offset += 2
      end
      number = IO::ByteFormat::BigEndian.decode(UInt32, bytes[offset, 4]).to_i
      length.should eq tunnel_message_bytesize(number)
      list_of_numbers << number
      offset += length
    end
    list_of_numbers
  end

  # A client WebSocket frame (binary, masked with a zero key) of *bytesize*
  # bytes.
  def self.client_message(bytesize : Int32) : Bytes
    frame = IO::Memory.new
    frame.write_byte(0x82_u8)
    if bytesize <= 125
      frame.write_byte(0x80_u8 | bytesize.to_u8)
    else
      frame.write_byte(0xFE_u8)
      frame.write_bytes(bytesize.to_u16, IO::ByteFormat::BigEndian)
    end
    frame.write(Bytes.new(4))
    frame.write(Bytes.new(bytesize, 'c'.ord.to_u8))
    frame.to_slice
  end

  # Waits up to *timeout* for the block to return true; returns whether
  # it did.
  def self.wait_until(timeout : Time::Span = 5.seconds, & : -> Bool) : Bool
    deadline = Time.instant + timeout
    until yield
      return false if Time.instant > deadline
      sleep 1.millisecond
    end
    true
  end

  # Opens a tunnel on *path* and waits for its 200; returns its stream id.
  def self.open_tunnel(client : HTTP2TestClient, path : String) : Int32
    tunnel_id = client.send_request("CONNECT", path, [{":protocol", "websocket"}], sends_body_later: true)
    wait_until { client.stream(tunnel_id).status == 200 }.should be_true
    tunnel_id
  end

  # Returns whether *connection* is idle: one stream, no fiber holding the
  # right to write, and nothing queued in the core, so the next tunnel
  # message goes out directly.
  def self.idle?(connection : Amber::HTTP2::ServeConnection) : Bool
    connection.@lock.synchronize do
      connection.@streams.size == 1 && !connection.@is_writing.get && connection.@core.outbound_bytes == 0
    end
  end

  # Opens a "/race" tunnel, lets its sender send the first message on the
  # idle connection, which goes out directly, and, once the client has
  # read it, sends GETs, PINGs and tunnel messages of its own while the
  # server sends the rest; checks every frame arrived, the tunnel's
  # messages in order, and that a direct send happened.
  def self.race_and_check_every_frame(port : Int32, accepted : Channel({ObservedSocket, Amber::HTTP2::ServeConnection})) : Nil
    # This example's own channel for its handler's outcome.
    outcomes = Channel(String).new(1)
    self.race_handler_outcomes = outcomes
    client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port))
    observed_socket, connection = SpecSignal.receive_or_fail(accepted, "the server to accept the connection")
    tunnel_id = open_tunnel(client, "/race")
    wait_until { idle?(connection) } || fail "the connection never went idle before the race"
    race_sender_release.send(nil)
    first_frame_bytesize = 2 + tunnel_message_bytesize(0)
    wait_until { client.received_data_bytesize.get >= first_frame_bytesize } || fail "the client never read message 0"
    # The arranged direct send: message 0 found the connection idle and
    # was the first message to go out directly.
    observed_socket.direct_send_count.should be > 0
    observed_socket.first_direct_send_bytesize.should eq first_frame_bytesize

    list_of_done = Channel(Nil).new(3)
    list_of_get_ids = [] of Int32
    spawn(name: "direct send race gets") do
      GET_COUNT.times { list_of_get_ids << client.send_request("GET", "/body") }
      list_of_done.send(nil)
    end
    spawn(name: "direct send race pings") do
      PING_COUNT.times do |index|
        client.write_frame(H2::PingFrame.new(index.to_u64, ack: false))
        Fiber.yield
      end
      list_of_done.send(nil)
    end
    spawn(name: "direct send race client messages") do
      # 400 messages of 1,000 bytes: the server owes several
      # WINDOW_UPDATEs for them as its handler reads.
      CLIENT_MESSAGE_COUNT.times do
        client.send_body(tunnel_id, client_message(1_000), ends_stream: false)
      end
      list_of_done.send(nil)
    end
    3.times { list_of_done.receive }

    list_of_get_ids.each do |get_id|
      result = client.response(get_id, 30.seconds)
      result.status.should eq 200
      result.body.size.should eq GET_BODY_BYTESIZE
    end
    # Ends the client's side: the handler returns once its sender is
    # done, and the tunnel's END_STREAM follows its last message.
    client.send_body(tunnel_id, Bytes.empty)
    result = client.response(tunnel_id, 60.seconds)
    result.has_ended?.should be_true
    list_of_message_numbers(result.body.to_slice).should eq (0...TUNNEL_MESSAGE_COUNT).to_a
    # The handler ended the tunnel after its sender finished, not after
    # giving up on it.
    SpecSignal.receive_or_fail(outcomes, "the race handler's outcome").should eq "finished"

    wait_until(10.seconds) { client.ping_acknowledgment_count.get >= PING_COUNT }
    client.ping_acknowledgment_count.get.should eq PING_COUNT
    observed_socket.direct_send_count.should be > 0
    client.close
  end

  # Opens an "/answer" tunnel on a gated connection whose client neither
  # opens windows nor sends anything unasked, and holds the server's next
  # write, which is the direct send of the answer to one client message.
  # Yields the client, the socket, the connection and the held write.
  def self.with_held_direct_send(performed : Channel(Nil)? = nil, &)
    # A long inline serve limit keeps the watchdog from starting a writer.
    serving(->(socket : TCPSocket) { GatedSocket.new(socket).as(ObservedSocket) }, 1.hour, performed) do |port, accepted|
      client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port))
      # No WINDOW_UPDATE for the answer: no later frame wakes a writer.
      client.opens_windows = false
      observed_socket, connection = SpecSignal.receive_or_fail(accepted, "the server to accept the connection")
      gated_socket = observed_socket.as?(GatedSocket) || fail("the socket is not gated")
      tunnel_id = open_tunnel(client, "/answer")
      gated_socket.hold_next_write
      client.send_body(tunnel_id, client_message(10), ends_stream: false)
      held_write = Bytes.empty
      select
      when held_write = gated_socket.write_held.receive
      when timeout(5.seconds)
        fail "the answer was never written"
      end
      starts_direct_send?(held_write).should be_true
      yield client, gated_socket, connection, held_write
      client.close
    end
  end
end

describe Amber::HTTP2::ServeConnection do
  describe "#send_frame_directly" do
    it "delivers every tunnel message in order while other streams, WINDOW_UPDATEs and PING acknowledgments queue frames" do
      DirectSendRaceSpec.serving(->(socket : TCPSocket) { DirectSendRaceSpec::ObservedSocket.new(socket) }) do |port, accepted|
        DirectSendRaceSpec.race_and_check_every_frame(port, accepted)
      end
    end

    it "delivers every tunnel message in order when each socket write lets other fibers queue frames first" do
      wrap = ->(socket : TCPSocket) { DirectSendRaceSpec::YieldingSocket.new(socket).as(DirectSendRaceSpec::ObservedSocket) }
      DirectSendRaceSpec.serving(wrap) do |port, accepted|
        DirectSendRaceSpec.race_and_check_every_frame(port, accepted)
      end
    end

    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
      it "delivers every tunnel message in order with the connection on four threads" do
        DirectSendRaceSpec.in_parallel_context do
          DirectSendRaceSpec.serving(->(socket : TCPSocket) { DirectSendRaceSpec::ObservedSocket.new(socket) }) do |port, accepted|
            DirectSendRaceSpec.race_and_check_every_frame(port, accepted)
          end
        end
      end

      it "writes every PING acknowledgment raced against a direct send, on four threads, with nothing else to wake a writer" do
        DirectSendRaceSpec.in_parallel_context do
          wrap = ->(socket : TCPSocket) { DirectSendRaceSpec::ObservedSocket.new(socket) }
          DirectSendRaceSpec.serving(wrap, 1.hour) do |port, accepted|
            client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port), initial_window_size: Int32::MAX)
            client.send_window_update(0, Int32::MAX - 65_535)
            client.opens_windows = false
            observed_socket, connection = SpecSignal.receive_or_fail(accepted, "the server to accept the connection")
            tunnel_id = DirectSendRaceSpec.open_tunnel(client, "/answer")
            message = DirectSendRaceSpec.client_message(1)
            answer_frame_bytesize = DirectSendRaceSpec::ANSWER_BYTESIZE + 2
            # The answer to a message with no PING beside it, on the idle
            # connection, goes out directly, however the rounds below go.
            DirectSendRaceSpec.wait_until { DirectSendRaceSpec.idle?(connection) } || fail "the connection never went idle before the rounds"
            client.send_body(tunnel_id, message, ends_stream: false)
            DirectSendRaceSpec.wait_until { client.received_data_bytesize.get == answer_frame_bytesize } || fail "the client never read the lone answer"
            observed_socket.direct_send_count.should eq 1
            DirectSendRaceSpec::PARALLEL_ROUND_COUNT.times do |round|
              # The answer goes out directly while the reader queues the
              # PING's acknowledgment and wants a writer.
              client.send_body(tunnel_id, message, ends_stream: false)
              client.write_frame(H2::PingFrame.new(round.to_u64, ack: false))
              has_arrived = DirectSendRaceSpec.wait_until(2.seconds) do
                client.ping_acknowledgment_count.get == round + 1 &&
                  client.received_data_bytesize.get == (round + 2) * answer_frame_bytesize
              end
              fail "round #{round}: #{client.ping_acknowledgment_count.get} acknowledgments, " \
                   "#{client.received_data_bytesize.get} answer bytes" unless has_arrived
            end
            observed_socket.direct_send_count.should be > 0
            client.close
          end
        end
      end
    {% end %}

    it "writes a frame queued while a direct sender held the right to write once that sender gives the right up" do
      DirectSendRaceSpec.with_held_direct_send do |client, gated_socket, connection|
        # The reader queues the PING's acknowledgment and wants the writer,
        # which the direct sender holds.
        client.write_frame(H2::PingFrame.new(7_u64, ack: false))
        DirectSendRaceSpec.wait_until { connection.@is_write_pending.get }.should be_true
        gated_socket.release_held_write

        # Nothing else happens on the connection: only the direct sender's
        # release can write the acknowledgment.
        DirectSendRaceSpec.wait_until { client.ping_acknowledgment_count.get == 1 }.should be_true
        DirectSendRaceSpec.wait_until { client.received_data_bytesize.get >= DirectSendRaceSpec::ANSWER_BYTESIZE + 2 }.should be_true
        gated_socket.direct_send_count.should eq 1
      end
    end

    it "closes the connection when an abort arrives while a direct sender holds the right to write" do
      performed = Channel(Nil).new(1)
      DirectSendRaceSpec.with_held_direct_send(performed) do |client, gated_socket, connection|
        connection.abort
        connection.over?.should be_false
        gated_socket.release_held_write
        # The release finds the writer wanted, writes the GOAWAY and tears
        # the connection down; `#perform` returns.
        select
        when client.goaway_received.receive
        when timeout(5.seconds)
          fail "no GOAWAY after the abort"
        end
        DirectSendRaceSpec.wait_until { connection.over? }.should be_true
        select
        when performed.receive
        when timeout(5.seconds)
          fail "#perform did not return"
        end
      end
    end

    it "gives up the right to write, closes the connection and raises to the sender when a direct write fails" do
      performed = Channel(Nil).new(1)
      # Errors a send of an earlier example's tunnel raised at its end.
      loop do
        select
        when DirectSendRaceSpec.answer_errors.receive
        else
          break
        end
      end
      DirectSendRaceSpec.with_held_direct_send(performed) do |client, gated_socket, connection|
        gated_socket.release_held_write(fails: true)
        first_error = SpecSignal.receive_or_fail(DirectSendRaceSpec.answer_errors, "the error of the held direct write")
        first_error.should be_a(IO::Error)
        first_error.message.should eq "the held write failed"
        DirectSendRaceSpec.wait_until { connection.over? }.should be_true
        # The connection is over: the next send finds the tunnel (or its
        # stream) closed and raises at once, writing nothing.
        DirectSendRaceSpec.later_send_allowed.send(nil)
        later_error = SpecSignal.receive_or_fail(DirectSendRaceSpec.answer_errors, "the error of the send after the connection ended")
        later_error.should be_a(IO::Error)
        later_error.message.should_not eq "the held write failed"
        client.wait_until_closed.should be_true
        select
        when performed.receive
        when timeout(5.seconds)
          fail "#perform did not return"
        end
        # The held write was the direct send's first (checked above); it failed.
      end
    end

    it "queues the message instead while another stream is open on the connection" do
      wrap = ->(socket : TCPSocket) { DirectSendRaceSpec::ObservedSocket.new(socket) }
      DirectSendRaceSpec.serving(wrap) do |port, accepted|
        client = HTTP2TestClient.new(TCPSocket.new("127.0.0.1", port))
        observed_socket, _connection = SpecSignal.receive_or_fail(accepted, "the server to accept the connection")
        tunnel_id = DirectSendRaceSpec.open_tunnel(client, "/answer")
        answer_frame_bytesize = DirectSendRaceSpec::ANSWER_BYTESIZE + 2

        # A lone tunnel's answer goes out directly.
        client.send_body(tunnel_id, DirectSendRaceSpec.client_message(1), ends_stream: false)
        DirectSendRaceSpec.wait_until { client.received_data_bytesize.get == answer_frame_bytesize }.should be_true
        observed_socket.direct_send_count.should eq 1

        # With a GET open beside it, the answer is queued for the writer, so
        # a sender never waits on this connection's socket for a stream that
        # shares it.
        held_id = client.send_request("GET", "/hold")
        client.send_body(tunnel_id, DirectSendRaceSpec.client_message(1), ends_stream: false)
        DirectSendRaceSpec.wait_until { client.received_data_bytesize.get == 2 * answer_frame_bytesize }.should be_true
        observed_socket.direct_send_count.should eq 1

        DirectSendRaceSpec.held_request_release.send(nil)
        client.response(held_id).body.size.should eq DirectSendRaceSpec::GET_BODY_BYTESIZE
        # Once the GET's stream is gone, answers go out directly again.
        DirectSendRaceSpec.wait_until do
          client.send_body(tunnel_id, DirectSendRaceSpec.client_message(1), ends_stream: false)
          sleep 5.milliseconds
          observed_socket.direct_send_count > 1
        end.should be_true
        client.close
      end
    end
  end
end
