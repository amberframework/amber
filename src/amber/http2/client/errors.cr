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
    # it, a write failed, or the client was closed.
    class ConnectionLostError < Error
    end

    # The server sent an HTTP/1.1 response head the client cannot read: a
    # malformed status line or header field. The connection is closed.
    class InvalidResponseError < Error
    end

    # A wait ran past its bound: the connect timeout, the read timeout (for
    # the response's header block, or for each body read), or the PING
    # timeout of a server that stopped answering.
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

    # The connection broke the HTTP/2 protocol: the server sent GOAWAY with
    # an error code, or the client found a connection error in what the
    # server sent (it then sends GOAWAY with *error_code* itself).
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
