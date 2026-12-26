module Amber::HTTP2
  class Client
    # The base of every error the client raises. It is an `IO::Error`, as
    # the errors of stdlib `HTTP::Client` are, so code written for stdlib
    # that rescues `IO::Error` keeps working after the switch.
    class Error < IO::Error
    end

    # The client could not reach the server: the name did not resolve, the
    # connection was refused, or the TLS handshake failed.
    class ConnectionFailedError < Error
    end

    # The connection ended while the request was open: the server closed
    # it (before its response, or partway through the response's head or
    # body), a write failed, or the client was closed. For an HTTP/1.1
    # response head the message says what had arrived when the server
    # closed the connection: nothing, part of a status line, an interim
    # response with no final one after it, or part of a header section.
    class ConnectionLostError < Error
    end

    # The server sent an HTTP/1.1 response the client cannot read: a
    # malformed status line or header field, a header section past the
    # stdlib parser's limit, a `Transfer-Encoding` other than the one coding
    # `chunked` (read in any letter case, without the spaces and tabs around
    # it), a `Content-Length` that is no decimal number within `UInt64`, or a body the stdlib reader
    # refused with an `ArgumentError` (Crystal 1.22.3 refuses an invalid
    # trailer that way; a malformed chunk size is reported as a failed read
    # and raises `ConnectionLostError`). The connection is closed.
    #
    # The limit is 16,384 bytes of header fields as the parser counts them:
    # a line that one read holds whole counts with its line end, a line that
    # spans reads counts without it. A section that arrives in one read is
    # read up to 16,384 bytes; the longest section the parser takes is
    # 32,765 bytes, when every line spans reads.
    class InvalidResponseError < Error
    end

    # A wait ran past its bound: the connect timeout, the read timeout (for
    # the response's header block, or for each body read), the request
    # timeout (for the whole request, the opening of its connection
    # included), or the PING timeout of a server that stopped answering.
    class TimeoutError < Error
    end

    # The server reset the request's stream (RST_STREAM), or the client did
    # for a stream error the server caused. `error_code` is the RFC 9113
    # section 7 code; `error_code_value` keeps a code RFC 9113 does not
    # define, which reads as INTERNAL_ERROR.
    class StreamResetError < Error
      getter error_code : ErrorCode
      getter error_code_value : UInt32

      def initialize(stream_id : Int32, @error_code : ErrorCode, @error_code_value : UInt32 = error_code.value)
        super("HTTP/2 stream #{stream_id} was reset with #{error_code}")
      end
    end

    # The server refused the request before processing any of it: RST_STREAM
    # REFUSED_STREAM, or a GOAWAY whose last stream id is below the
    # request's. RFC 9113 section 8.7 makes such a request safe to send
    # again, whatever its method; the client does so up to `max_retries`
    # times and raises this error only when the retries run out or the
    # request body cannot be sent again.
    class StreamRefusedError < StreamResetError
    end

    # The client found an HTTP/2 connection error in what the server sent,
    # such as a frame or a setting RFC 9113 does not allow. It sends GOAWAY
    # with `error_code`, closes the connection, and raises this error for
    # each request still open on it.
    #
    # A GOAWAY from the server does not raise this error, whatever code it
    # carries. A request at or below its last stream id may still get its
    # response; when the connection closes first, it raises
    # `ConnectionLostError`. A request above that id was refused: the client
    # sends it again or raises `StreamRefusedError`, unless its response had
    # begun, which raises `ConnectionLostError`.
    class ProtocolError < Error
      getter error_code : ErrorCode

      def initialize(message : String, @error_code : ErrorCode)
        super(message)
      end
    end

    # A response body coded with gzip, deflate or Brotli could not be
    # decoded: it is malformed, or it passed a limit of
    # `HTTP_CLIENT_RESPONSE` (output size, expansion ratio, work).
    class DecodingError < Error
    end

    # A response body was larger than the client's
    # `max_response_body_bytesize`, which bounds the bodies the non-block
    # forms (`get`, `exec` and the others without a block) read into
    # memory. Stream a larger body with the block form instead.
    class ResponseTooLargeError < Error
    end

    # A WebSocket over HTTP/2 could not open because the server does not
    # offer it: the connection is HTTP/1.1 (no `h2` in ALPN, or a plaintext
    # client without `h2c`), or the server's SETTINGS did not carry
    # SETTINGS_ENABLE_CONNECT_PROTOCOL 1 (RFC 8441 section 3).
    class ExtendedConnectUnavailableError < Error
    end

    # The server answered a WebSocket's extended CONNECT with a status other
    # than 2xx; `status` is that status (a 404 for a path with no socket
    # route, 426 for an unsupported `sec-websocket-version`).
    class WebSocketRefusedError < Error
      getter status : ::HTTP::Status

      def initialize(@status : ::HTTP::Status)
        super("The server refused the WebSocket with #{@status.code}")
      end
    end

    # The client itself ended the stream (`WebSocketSession#abort`, or a
    # request that released it) while a read or a send on it was still
    # waiting, in this fiber or another, or before every body byte that had
    # arrived was read.
    class StreamClosedError < Error
    end

    # The server broke the WebSocket protocol (RFC 6455). It sent a masked
    # frame (found on Crystal 1.22 and later, whose stdlib checks the mask
    # bit), a frame with a reserved opcode, or a control frame over 125
    # bytes or fragmented: the client has closed the WebSocket with 1002
    # (protocol error). Or it sent a message over the session's
    # `max_message_bytesize`: the client has closed with 1009 (message too
    # big). Either way the client has released the stream.
    class WebSocketProtocolError < Error
    end

    # The caller abandoned the request (`Client#exec`'s `abandon:` signal)
    # before it finished. Its connection was closed, never kept for another
    # request (one still being opened goes on for the other requests that
    # wait for it), and its place under `max_http1_connections` (or its HTTP/2
    # stream, reset with CANCEL) was given back; the error that ended the
    # request, when one did, is the cause.
    class AbandonedError < Error
    end

    # Raised inside the client when a connection no longer takes new
    # streams (it is going away, closing, or an HTTP/1.1 connection the
    # server closed). The request had not been sent, so the client opens a
    # new connection and sends it there.
    #
    # :nodoc:
    class UnusableConnectionError < Error
    end
  end
end
