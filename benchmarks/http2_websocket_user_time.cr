# Measures the server's user CPU time per WebSocket message over HTTP/2
# (RFC 8441), with many connections open and one WebSocket on each, so the
# objects a message touches are cache misses, as they are on a busy server.
#
#   crystal build --release --no-debug benchmarks/http2_websocket_user_time.cr -o user_time
#   ulimit -n 10000
#   ./user_time drive ./user_time [tls|h2c] [echo|room] [connections] [rounds] [payload bytes]
#
# `drive SERVER` starts *SERVER* (this program, built from any commit) as a
# process of its own, opens the connections, and sends one message on each
# per round. The server answers:
#
# - `echo`: each message to its sender (one in, one out);
# - `room`: each message to the other three connections of its room of
#   four, from the sender's fiber, as a game relay does (one in, three out).
#
# The driver reads a round's answers before the next round. After a warm-up
# the server's own `getrusage` is read around the measured rounds, so
# neither the driver nor the connections' opening is counted. The driver's
# windows are a browser's (6 MiB a stream, 15 MiB a connection), refilled
# once half is used. Prints one line of `key=value` pairs.
#
# `benchmarks/compare_http2_websocket_user_time.rb` alternates two builds
# and prints the difference with its confidence interval.
require "file_utils"
require "http/web_socket"
require "../src/amber/exceptions/configuration_error"
require "../src/amber/configuration/http2_config"
require "../src/amber/http2"
require "../src/amber/server/ssl"
require "../src/amber/tls"
require "../src/amber/websockets/bounded_protocol"

module Amber::Benchmarks::HTTP2WebSocketUserTime
  PLAYERS_PER_ROOM = 4
  CHAIN_SCRIPT     = File.expand_path("../spec/fixtures/tls/make_spec_chain.sh", __DIR__)

  # Answers each message as the workload says.
  class AnsweringHandler
    include HTTP::Handler

    getter message_count = 0_i64

    def initialize(@serves_rooms : Bool)
      @list_of_rooms = {} of Int32 => Array(HTTP::WebSocket)
    end

    def call(context : HTTP::Server::Context) : Nil
      room_number = context.request.path.lchop('/').to_i
      response = context.response
      response.status = :ok
      response.upgrade do |io|
        protocol = Amber::WebSockets::BoundedProtocol.new(io, 1_048_576, sync_close: false)
        websocket = HTTP::WebSocket.new(protocol)
        room = @list_of_rooms[room_number] ||= [] of HTTP::WebSocket
        room << websocket
        websocket.on_binary do |message|
          @message_count += 1
          if @serves_rooms
            room.each do |member|
              next if member.same?(websocket)
              member.send(message)
              @message_count += 1
            end
          else
            websocket.send(message)
            @message_count += 1
          end
        end
        websocket.run
      end
    end
  end

  # Serves until its standard input ends. Each line read there is answered
  # with the user and system time used so far, in microseconds, and the
  # messages handled, in and out.
  def self.serve(is_tls : Bool, serves_rooms : Bool, work_directory : String) : Nil
    handler = AnsweringHandler.new(serves_rooms)
    server = Amber::HTTP2::DualProtocolServer.new(handler, Amber::Configuration::HTTP2Config.new)
    address = if is_tls
                Amber::TLS::Backend.bind_listener(server, "127.0.0.1", 0,
                  File.join(work_directory, "localhost_private_key.pem"), File.join(work_directory, "localhost_chain.pem"), false)
              else
                server.bind_tcp("127.0.0.1", 0)
              end
    spawn(name: "user time server") { server.listen }
    STDOUT.puts address.port
    STDOUT.flush
    while STDIN.gets
      LibC.getrusage(LibC::RUSAGE_SELF, out usage)
      user = usage.ru_utime.tv_sec.to_i64 * 1_000_000 + usage.ru_utime.tv_usec
      system = usage.ru_stime.tv_sec.to_i64 * 1_000_000 + usage.ru_stime.tv_usec
      STDOUT.puts "#{user} #{system} #{handler.message_count}"
      STDOUT.flush
    end
  end

  # One client connection with one WebSocket, which speaks just enough
  # HTTP/2 to send masked messages and count the bytes that come back.
  class ClientConnection
    STREAM_WINDOW     =  6_291_456
    CONNECTION_WINDOW = 15_728_640

    getter answered_bytesize = 0_i64
    @unacknowledged_bytesize = 0
    @frame_header = Bytes.new(9)
    @payload = Bytes.new(16_384)

    def initialize(@io : IO, room_number : Int32)
      @io << "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
      settings = IO::Memory.new
      settings.write_bytes(4_u16, IO::ByteFormat::BigEndian)
      settings.write_bytes(STREAM_WINDOW.to_u32, IO::ByteFormat::BigEndian)
      write_frame(4_u8, 0_u8, 0, settings.to_slice)
      write_window_update(0, CONNECTION_WINDOW - 65_535)
      block = IO::Memory.new
      { {":method", "CONNECT"}, {":protocol", "websocket"}, {":scheme", "https"}, {":path", "/#{room_number}"},
       {":authority", "localhost"}, {"sec-websocket-version", "13"} }.each do |name, value|
        # A literal field without indexing, its strings not Huffman coded.
        block.write_byte(0_u8)
        block.write_byte(name.bytesize.to_u8)
        block << name
        block.write_byte(value.bytesize.to_u8)
        block << value
      end
      write_frame(1_u8, 4_u8, 1, block.to_slice)
      @io.flush
      until read_frame == 1_u8
      end
    end

    def send(data_frame : Bytes) : Nil
      @io.write(data_frame)
      @io.flush
    end

    # Reads frames until *bytesize* bytes of answers arrived in all.
    def read_answers_until(bytesize : Int64) : Nil
      while @answered_bytesize < bytesize
        read_frame
      end
      raise "#{@answered_bytesize} bytes answered, not #{bytesize}" if @answered_bytesize > bytesize
    end

    # Reads one frame, answers it when HTTP/2 asks for that, and returns its
    # type.
    private def read_frame : UInt8
      @io.read_fully(@frame_header)
      bytesize = (@frame_header[0].to_i << 16) | (@frame_header[1].to_i << 8) | @frame_header[2]
      payload = @payload[0, bytesize]
      @io.read_fully(payload)
      type = @frame_header[3]
      is_acknowledgment = @frame_header[4] & 1 == 1
      case type
      when 0_u8
        @answered_bytesize += bytesize
        @unacknowledged_bytesize += bytesize
        if @unacknowledged_bytesize >= STREAM_WINDOW // 2
          write_window_update(0, @unacknowledged_bytesize)
          write_window_update(1, @unacknowledged_bytesize)
          @unacknowledged_bytesize = 0
          @io.flush
        end
      when 3_u8, 7_u8
        raise "the server ended the connection (frame type #{type})"
      when 4_u8, 6_u8
        unless is_acknowledgment
          write_frame(type, 1_u8, 0, type == 6_u8 ? payload : Bytes.empty)
          @io.flush
        end
      end
      type
    end

    private def write_window_update(stream_id : Int32, increment : Int32) : Nil
      payload = Bytes.new(4)
      IO::ByteFormat::BigEndian.encode(increment, payload)
      write_frame(8_u8, 0_u8, stream_id, payload)
    end

    private def write_frame(type : UInt8, flags : UInt8, stream_id : Int32, payload : Bytes) : Nil
      @io.write(HTTP2WebSocketUserTime.frame_header(payload.size, type, flags, stream_id))
      @io.write(payload)
    end
  end

  def self.frame_header(bytesize : Int32, type : UInt8, flags : UInt8, stream_id : Int32) : Bytes
    header = Bytes.new(9)
    IO::ByteFormat::BigEndian.encode((bytesize.to_u32 << 8) | type, header[0, 4])
    header[4] = flags
    IO::ByteFormat::BigEndian.encode(stream_id, header[5, 4])
    header
  end

  # Returns *payload* as a WebSocket message in one DATA frame of stream 1.
  def self.message_in_data_frame(payload : Bytes) : Bytes
    message = IO::Memory.new
    HTTP::WebSocket::Protocol.new(message, masked: true).send(payload)
    frame_header(message.size, 0_u8, 0_u8, 1) + message.to_slice
  end

  def self.unmasked_message_bytesize(payload : Bytes) : Int32
    message = IO::Memory.new
    HTTP::WebSocket::Protocol.new(message).send(payload)
    message.size
  end

  def self.open_client_socket(is_tls : Bool, port : Int32, work_directory : String) : IO
    socket = TCPSocket.new("127.0.0.1", port)
    socket.tcp_nodelay = true
    return socket unless is_tls
    context = ::Beryl::TLS::Context::Client.new
    context.ca_certificates = File.join(work_directory, "ca.pem")
    context.alpn_protocol = "h2"
    ::Beryl::TLS::Socket::Client.new(socket, context, sync_close: true, hostname: "localhost")
  end

  def self.drive(server_program : String, transport : String, workload : String, connection_count : Int32,
                 round_count : Int32, payload_bytesize : Int32) : Nil
    is_tls = transport == "tls"
    answer_count = workload == "room" ? PLAYERS_PER_ROOM - 1 : 1
    work_directory = File.tempname("http2-websocket-user-time")
    Dir.mkdir_p(work_directory)
    if is_tls
      made = Process.run("/bin/bash", [CHAIN_SCRIPT, work_directory], output: Process::Redirect::Close, error: STDERR)
      abort "make_spec_chain.sh failed" unless made.success?
    end
    server = Process.new(server_program, ["serve", transport, workload, work_directory],
      input: Process::Redirect::Pipe, output: Process::Redirect::Pipe, error: Process::Redirect::Inherit)
    port = (server.output.gets || abort "the server did not start").to_i
    list_of_connections = Array.new(connection_count) do |index|
      ClientConnection.new(open_client_socket(is_tls, port, work_directory), index // PLAYERS_PER_ROOM)
    end
    payload = Bytes.new(payload_bytesize) { |index| index.to_u8! }
    data_frame = message_in_data_frame(payload)
    answer_bytesize = unmasked_message_bytesize(payload).to_i64 * answer_count
    rounds_done = 0
    play = ->(count : Int32) do
      count.times do
        rounds_done += 1
        list_of_connections.each(&.send(data_frame))
        list_of_connections.each(&.read_answers_until(answer_bytesize * rounds_done))
      end
    end
    play.call(Math.max(round_count // 10, 20))
    user_before, system_before, messages_before = read_usage(server)
    started_at = Time.instant
    play.call(round_count)
    wall = Time.instant - started_at
    user_after, system_after, messages_after = read_usage(server)
    message_count = messages_after - messages_before
    expected_count = round_count.to_i64 * connection_count * (1 + answer_count)
    abort "#{message_count} messages, not #{expected_count}" unless message_count == expected_count
    STDOUT.puts "transport=#{transport} workload=#{workload} connections=#{connection_count} payload=#{payload_bytesize} " \
                "messages=#{message_count} user_us_per_message=#{((user_after - user_before) / message_count).round(4)} " \
                "system_us_per_message=#{((system_after - system_before) / message_count).round(4)} " \
                "wall_s=#{wall.total_seconds.round(2)}"
  ensure
    server.try &.terminate(graceful: false)
    server.try &.wait
    FileUtils.rm_rf(work_directory) if work_directory
  end

  private def self.read_usage(server : Process) : {Int64, Int64, Int64}
    server.input.puts "usage"
    server.input.flush
    user, system, messages = (server.output.gets || abort "the server stopped").split.map(&.to_i64)
    {user, system, messages}
  end

  def self.run(arguments : Array(String)) : Nil
    if arguments[0]? == "serve"
      serve(arguments[1] == "tls", arguments[2] == "room", arguments[3])
    elsif arguments[0]? == "drive" && (server_program = arguments[1]?)
      drive(server_program, arguments[2]? || "tls", arguments[3]? || "echo", (arguments[4]? || "800").to_i,
        (arguments[5]? || "300").to_i, (arguments[6]? || "36").to_i)
    else
      abort "usage: http2_websocket_user_time drive SERVER_PROGRAM [tls|h2c] [echo|room] [connections] [rounds] [payload bytes]"
    end
  end
end

Amber::Benchmarks::HTTP2WebSocketUserTime.run(ARGV)
