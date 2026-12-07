# Counts the connection lock takes an HTTP/2 tunnel's WebSocket decoder
# makes per inbound message (H2F-3), on one h2c connection over loopback.
#
# A raw client opens one WebSocket over HTTP/2 (RFC 8441) and sends 1,000
# masked binary messages of each size, one DATA frame per message; the
# server's handler decodes them with `HTTP::WebSocket::Protocol`, as the
# relay's `BoundedProtocol` does. While the handler's fiber is inside
# `RequestBody#read`, every take of the connection's lock is counted, split
# into those of `ServeConnection#read_request_body` (one per read before
# H2F-3, one per DATA frame after it) and the rest (the handler's own
# socket reads: `#wait_for_request_data` and what it calls).
#
#   crystal-alpha run benchmarks/http2_tunnel_read_locks.cr
#
# It prints one line per message size:
#   size=36 messages=1000 reads=... read_request_body_locks=... other_locks=... locks_per_message=...
require "../src/amber"
require "../spec/support/http2_test_client"

module Amber::Benchmarks::TunnelReadLocks
  MESSAGE_COUNT         = 1_000
  LIST_OF_MESSAGE_SIZES = [36, 2_508]

  # The counts, kept by the probe below. One handler fiber reads, so the
  # counters need no lock of their own; they are read once it has signaled.
  class Counts
    property reading_fiber : Fiber? = nil
    property connection_lock : Sync::Mutex? = nil
    property? is_in_read_request_body = false
    property read_count = 0
    property read_request_body_lock_count = 0
    property other_lock_count = 0

    def reset : Nil
      @read_count = 0
      @read_request_body_lock_count = 0
      @other_lock_count = 0
    end
  end

  COUNTS = Counts.new

  # Upgrades to a WebSocket and decodes messages, telling the program each
  # time it has received `MESSAGE_COUNT` of them.
  class DecodingHandler
    include HTTP::Handler

    getter batches_received = Channel(Nil).new(1)

    def call(context : HTTP::Server::Context) : Nil
      context.response.status = :ok
      context.response.upgrade do |io|
        COUNTS.reading_fiber = Fiber.current
        protocol = HTTP::WebSocket::Protocol.new(io, sync_close: false)
        buffer = Bytes.new(4_096)
        received = 0
        loop do
          frame_info = protocol.receive(buffer)
          break if frame_info.opcode.close?
          next unless frame_info.final
          received += 1
          if received == MESSAGE_COUNT
            received = 0
            @batches_received.send(nil)
          end
        end
      end
    end
  end

  def self.masked_binary_frame(size : Int32) : Bytes
    io = IO::Memory.new
    HTTP::WebSocket::Protocol.new(io, masked: true).send(Bytes.new(size, 0x61_u8))
    io.to_slice
  end

  def self.run : Nil
    listener = TCPServer.new("127.0.0.1", 0)
    handler = DecodingHandler.new
    policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
    accepted = Channel(Amber::HTTP2::ServeConnection).new(1)
    spawn(name: "tunnel read locks listener") do
      if socket = listener.accept?
        connection = Amber::HTTP2::ServeConnection.new(socket, handler, policy)
        accepted.send(connection)
        connection.perform
      end
    end
    socket = TCPSocket.new("127.0.0.1", listener.local_address.port)
    socket.tcp_nodelay = true
    client = HTTP2TestClient.new(socket)
    connection = accepted.receive
    COUNTS.connection_lock = connection.@lock
    stream_id = client.send_request("CONNECT", "/locks", [{":protocol", "websocket"}, {"sec-websocket-version", "13"}], sends_body_later: true)
    until client.stream(stream_id).list_of_headers.any?
      sleep 1.millisecond
    end
    LIST_OF_MESSAGE_SIZES.each do |size|
      frame = masked_binary_frame(size)
      COUNTS.reset
      MESSAGE_COUNT.times { client.send_body(stream_id, frame, ends_stream: false) }
      handler.batches_received.receive
      locks = COUNTS.read_request_body_lock_count + COUNTS.other_lock_count
      puts "size=#{size} messages=#{MESSAGE_COUNT} reads=#{COUNTS.read_count} " \
           "read_request_body_locks=#{COUNTS.read_request_body_lock_count} other_locks=#{COUNTS.other_lock_count} " \
           "locks_per_message=#{(locks / MESSAGE_COUNT).round(3)} " \
           "read_request_body_locks_per_message=#{(COUNTS.read_request_body_lock_count / MESSAGE_COUNT).round(3)}"
    end
    client.close
    listener.close
  end
end

# The probe: counts takes of the connection's lock by the reading fiber
# while it is inside `RequestBody#read`.
class Sync::Mutex
  def lock : Nil
    counts = Amber::Benchmarks::TunnelReadLocks::COUNTS
    if same?(counts.connection_lock) && Fiber.current.same?(counts.reading_fiber)
      if counts.is_in_read_request_body?
        counts.read_request_body_lock_count += 1
      else
        counts.other_lock_count += 1
      end
    end
    previous_def
  end
end

class Amber::HTTP2::RequestBody
  def read(slice : Bytes) : Int32
    counts = Amber::Benchmarks::TunnelReadLocks::COUNTS
    counts.read_count += 1 if Fiber.current.same?(counts.reading_fiber)
    previous_def
  end
end

class Amber::HTTP2::ServeConnection
  protected def read_request_body(body : RequestBody, stream : Stream, slice : Bytes) : Int32?
    counts = Amber::Benchmarks::TunnelReadLocks::COUNTS
    counts.is_in_read_request_body = true
    begin
      previous_def
    ensure
      counts.is_in_read_request_body = false
    end
  end
end

Amber::Benchmarks::TunnelReadLocks.run
