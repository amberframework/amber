module Amber::HTTP2
  class Client
    # One HTTP/1.1 connection of a `Client`: a TLS connection whose server
    # picked `http/1.1` (or nothing) in ALPN, or a plaintext connection the
    # client was not asked to speak h2c on. Requests use stdlib's HTTP/1.1
    # codec (`HTTP::Request#to_io` and `HTTP::Client::Response.from_io?`),
    # one at a time, and the connection is kept alive between them as the
    # server allows.
    #
    # A session belongs to one request at a time: the client takes it from
    # its idle list (or opens a new one) and gives it back once the request
    # is done, so no lock is held while the caller reads the response, and a
    # request made meanwhile, even from inside the caller's block, gets a
    # connection of its own.
    class HTTP1Session
      # The `Client#close` count when the session was opened; a session that
      # a `close` overtook is closed instead of kept.
      getter generation : Int32

      @is_usable = true
      @exchange_count = 0

      # *write_timeout* bounds each write to a server that takes no bytes.
      # The client passes its PING timeout, the same bound its HTTP/2
      # connections give a silent server, so both protocols give up on a
      # stalled server alike.
      # *tcp_socket* is the TCP connection under *socket* (the same object
      # in plaintext); `close` shuts it down first, which wakes a read in
      # flight.
      def initialize(@socket : IO, @tcp_socket : TCPSocket, @generation : Int32, write_timeout : Time::Span)
        socket = @socket
        socket.write_timeout = write_timeout if socket.responds_to?(:write_timeout=)
      end

      # Whether another request may use this connection.
      def usable? : Bool
        @is_usable
      end

      # Bounds the next read from the server.
      def read_timeout=(timeout : Time::Span) : Time::Span
        socket = @socket
        socket.read_timeout = timeout if socket.responds_to?(:read_timeout=)
        timeout
      end

      # Sends *request* and returns the response head: status, header
      # fields, and the coded body still to read from `body_io`.
      #
      # Only transport failures are handled here. A connection that served
      # earlier requests may have been closed by the server meanwhile; when
      # it fails before any response arrives and *request* is replayable
      # (stdlib's `HTTP::Request#replayable?`), this raises
      # `UnusableConnectionError` so the client sends it again on a new
      # connection. A read that runs out of time raises `TimeoutError`; any
      # other failure, `ConnectionLostError`.
      def send_request(request : ::HTTP::Request, clock : RequestClock) : ::HTTP::Client::Response
        raise UnusableConnectionError.new("The HTTP/1.1 connection is closed") unless @is_usable
        is_reused = @exchange_count > 0
        @exchange_count += 1
        self.read_timeout = clock.next_wait
        response = begin
          request.to_io(@socket)
          @socket.flush
          ::HTTP::Client::Response.from_io?(@socket, ignore_body: request.ignore_body?, decompress: false) { |head| head }
        rescue error : IO::TimeoutError
          close
          raise clock.timeout_error("No HTTP/1.1 response arrived")
        rescue error : IO::Error
          close
          if is_reused && request.replayable?
            raise UnusableConnectionError.new("The reused HTTP/1.1 connection failed: #{error.message}")
          end
          raise ConnectionLostError.new("The HTTP/1.1 connection failed: #{error.message}", cause: error)
        end
        unless response
          close
          raise UnusableConnectionError.new("The server had closed the reused HTTP/1.1 connection") if is_reused && request.replayable?
          raise ConnectionLostError.new("The server closed the HTTP/1.1 connection before it answered")
        end
        response
      end

      # Skips what is left of *response*'s body, so the next response starts
      # at its status line, and gives the connection up when that fails or
      # the server asked to close it.
      def finish(response : ::HTTP::Client::Response) : Nil
        return unless @is_usable
        if body_io = response.body_io?
          begin
            body_io.skip_to_end
          rescue error : IO::Error
            Log.debug { "HTTP/1.1 client connection: the body could not be skipped: #{error.message}" }
            close
            return
          end
        end
        close unless response.keep_alive?
      end

      # Closes the connection.
      def close : Nil
        return unless @is_usable
        @is_usable = false
        Client.shut_down_reading(@tcp_socket)
        @socket.close
      rescue error : IO::Error
        Log.debug { "HTTP/1.1 client connection close: #{error.message}" }
      end
    end
  end
end
