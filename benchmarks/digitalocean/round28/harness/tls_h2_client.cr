# One client connection for the Round 28 load-generator tools (card AC3): TCP, TLS 1.3 on
# OpenSSL with the groups and ALPN asked for, and, for HTTP/2, the client preface, the SETTINGS
# exchange and one GET on stream 1 read to its end. The connection is then left open, so
# `hold_idle_connections` can hold it and `run_full_handshakes` can close it.
#
# The tools are built with stock Crystal against the OpenSSL 3.5 release the harness builds on
# the load generator (remote/build_h2tools.sh). Given `--groups` (AC3 passes Chrome's offer), the client
# offers X25519MLKEM768 as h2load and `openssl s_time` do, and the server's group setting decides what
# is negotiated; without it, the client offers its OpenSSL build's own default groups.
require "http/client"
require "openssl"
require "socket"

module Round28
  # The OpenSSL control code behind the SSL_CTX_set1_groups_list macro.
  SSL_CTRL_SET_GROUPS_LIST = 92

  # Chrome's offer: X25519MLKEM768 and X25519 key shares (the `*` marks a group that gets a
  # share in the first ClientHello, OpenSSL 3.5 syntax), then P-256.
  DEFAULT_CLIENT_GROUPS = "*X25519MLKEM768:*X25519:P-256"

  # Raised when a connection does not complete as the cell asks (wrong ALPN, a GOAWAY, a status
  # other than 200, or the server closing first).
  class ClientConnectionError < Exception
  end

  # Opens client connections to one target with one TLS setting.
  class TLSH2Client
    HTTP2_PREFACE            = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".to_slice
    FRAME_TYPE_DATA          =  0x0_u8
    FRAME_TYPE_HEADERS       =  0x1_u8
    FRAME_TYPE_SETTINGS      =  0x4_u8
    FRAME_TYPE_PING          =  0x6_u8
    FRAME_TYPE_GOAWAY        =  0x7_u8
    FLAG_ACK                 =  0x1_u8
    FLAG_END_STREAM          =  0x1_u8
    FLAG_END_HEADERS         =  0x4_u8
    HPACK_INDEXED_STATUS_200 = 0x88_u8

    getter host : String
    getter port : Int32
    getter path : String
    getter? uses_tls : Bool
    getter? uses_http2 : Bool
    # The OpenSSL groups list to offer, or nil to offer the OpenSSL build's own defaults (AC1's
    # idle cells build against Ubuntu's OpenSSL 3.0, which knows no X25519MLKEM768).
    getter groups : String?

    def initialize(@host : String, @port : Int32, @path : String, @uses_tls : Bool, @uses_http2 : Bool,
                   @groups : String? = nil)
    end

    # The TLS context every connection shares: TLS 1.3 only, no session kept for resumption
    # (each handshake is a full one), the certificate unchecked (the session's self-signed one),
    # ALPN `h2` for HTTP/2.
    getter tls_context : OpenSSL::SSL::Context::Client do
      context = OpenSSL::SSL::Context::Client.insecure
      context.add_options(OpenSSL::SSL::Options::NO_TLS_V1_2)
      if list_of_groups = groups
        if LibSSL.ssl_ctx_ctrl(context, SSL_CTRL_SET_GROUPS_LIST, 0, list_of_groups.to_unsafe.as(Void*)) != 1
          raise OpenSSL::Error.new("SSL_CTX_set1_groups_list(#{list_of_groups})")
        end
      end
      context.alpn_protocol = "h2" if uses_http2?
      context
    end

    # Opens one connection and completes one GET on it; returns the open connection.
    def open : IO
      tcp_socket = TCPSocket.new(host, port, connect_timeout: 10.seconds)
      tcp_socket.read_timeout = 30.seconds
      tcp_socket.sync = false
      connection = uses_tls? ? tls_socket(tcp_socket) : tcp_socket
      begin
        if uses_http2?
          exchange_http2(connection)
        else
          exchange_http1(connection)
        end
      rescue error
        connection.close
        raise error
      end
      connection
    end

    private def tls_socket(tcp_socket : TCPSocket) : IO
      socket = OpenSSL::SSL::Socket::Client.new(tcp_socket, tls_context, sync_close: true)
      negotiated = socket.alpn_protocol
      if uses_http2? && negotiated != "h2"
        socket.close
        raise ClientConnectionError.new("ALPN negotiated #{negotiated.inspect}, not h2")
      end
      socket
    end

    private def exchange_http1(connection : IO) : Nil
      connection << "GET " << path << " HTTP/1.1\r\nHost: " << host << "\r\nConnection: keep-alive\r\n\r\n"
      connection.flush
      response = HTTP::Client::Response.from_io(connection)
      raise ClientConnectionError.new("status #{response.status_code}") unless response.status_code == 200
    end

    # The preface and an empty SETTINGS, then HEADERS for GET on stream 1 with END_STREAM;
    # answers the server's SETTINGS and PINGs and reads until stream 1 ends.
    private def exchange_http2(connection : IO) : Nil
      connection.write(HTTP2_PREFACE)
      write_frame(connection, FRAME_TYPE_SETTINGS, 0_u8, 0_u32, Bytes.empty)
      write_frame(connection, FRAME_TYPE_HEADERS, FLAG_END_STREAM | FLAG_END_HEADERS, 1_u32, request_header_block)
      connection.flush
      has_server_settings = false
      has_ended_stream = false
      status_is_200 = false
      until has_server_settings && has_ended_stream
        frame_type, flags, stream_id, payload = read_frame(connection)
        case frame_type
        when FRAME_TYPE_SETTINGS
          if flags & FLAG_ACK == 0
            write_frame(connection, FRAME_TYPE_SETTINGS, FLAG_ACK, 0_u32, Bytes.empty)
            connection.flush
            has_server_settings = true
          end
        when FRAME_TYPE_PING
          if flags & FLAG_ACK == 0
            write_frame(connection, FRAME_TYPE_PING, FLAG_ACK, 0_u32, payload)
            connection.flush
          end
        when FRAME_TYPE_GOAWAY
          raise ClientConnectionError.new("GOAWAY from the server")
        when FRAME_TYPE_HEADERS
          if stream_id == 1
            status_is_200 = self.class.status_200?(payload)
            has_ended_stream = true if flags & FLAG_END_STREAM != 0
          end
        when FRAME_TYPE_DATA
          has_ended_stream = true if stream_id == 1 && flags & FLAG_END_STREAM != 0
        end
      end
      raise ClientConnectionError.new("stream 1 did not answer 200") unless status_is_200
    end

    # `:method GET`, `:scheme`, then `:path` and `:authority` as literals without indexing
    # (RFC 7541 section 6.2.2), with no Huffman coding.
    private def request_header_block : Bytes
      io = IO::Memory.new
      io.write_byte(0x82_u8)
      io.write_byte(uses_tls? ? 0x87_u8 : 0x86_u8)
      write_literal(io, 4_u8, path)
      write_literal(io, 1_u8, "#{host}:#{port}")
      io.to_slice
    end

    private def write_literal(io : IO, name_index : UInt8, value : String) : Nil
      raise ArgumentError.new("header value longer than 126 bytes") if value.bytesize > 126
      io.write_byte(name_index)
      io.write_byte(value.bytesize.to_u8)
      io << value
    end

    # Returns whether a response header block starts with `:status 200` from the static table,
    # after any dynamic table size updates.
    def self.status_200?(block : Bytes) : Bool
      cursor = 0
      while cursor < block.size && block[cursor] & 0xE0_u8 == 0x20_u8
        has_continuation = block[cursor] & 0x1F_u8 == 0x1F_u8
        cursor += 1
        while has_continuation && cursor < block.size
          has_continuation = block[cursor] & 0x80_u8 != 0
          cursor += 1
        end
      end
      cursor < block.size && block[cursor] == HPACK_INDEXED_STATUS_200
    end

    private def write_frame(io : IO, frame_type : UInt8, flags : UInt8, stream_id : UInt32, payload : Bytes) : Nil
      io.write_byte(((payload.size >> 16) & 0xFF).to_u8)
      io.write_byte(((payload.size >> 8) & 0xFF).to_u8)
      io.write_byte((payload.size & 0xFF).to_u8)
      io.write_byte(frame_type)
      io.write_byte(flags)
      io.write_bytes(stream_id, IO::ByteFormat::BigEndian)
      io.write(payload)
    end

    private def read_frame(io : IO) : Tuple(UInt8, UInt8, UInt32, Bytes)
      header = Bytes.new(9)
      io.read_fully(header)
      length = (header[0].to_i32 << 16) | (header[1].to_i32 << 8) | header[2].to_i32
      stream_id = IO::ByteFormat::BigEndian.decode(UInt32, header[5, 4]) & 0x7FFF_FFFF_u32
      payload = Bytes.new(length)
      io.read_fully(payload)
      {header[3], header[4], stream_id, payload}
    end
  end
end
