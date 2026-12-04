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
    # connection of its own (up to `Client#max_http1_connections`).
    class HTTP1Session
      # The `Client#close` count when the session was opened; a session that
      # a `close` overtook is closed instead of kept.
      getter generation : Int32

      # False once the session may serve no more requests.
      @is_usable = Atomic(Bool).new(true)
      # False once the socket is closed; swapped, so one closer closes it.
      @is_open = Atomic(Bool).new(true)
      @exchange_count = 0

      # *tcp_socket* is the TCP connection under *socket* (the same object
      # in plaintext); `close` and `shut_down` act on it directly, which
      # wakes a read or write in flight.
      #
      # *write_timeout* bounds each write to a server that takes no bytes
      # when no request clock applies. The client passes its PING timeout,
      # the same bound its HTTP/2 connections give a silent server, so both
      # protocols give up on a stalled server alike.
      def initialize(@socket : IO, @tcp_socket : TCPSocket, @generation : Int32, write_timeout : Time::Span)
        socket = @socket
        socket.write_timeout = write_timeout if socket.responds_to?(:write_timeout=)
      end

      # Whether another request may use this connection.
      def usable? : Bool
        @is_usable.get
      end

      # Returns whether *request* may be sent again on a new connection after a
      # reused one failed: it has no body, and its method is safe or it carries
      # an idempotency key. The same rule as `HTTP::Request#replayable?`, which
      # Crystal 1.20 lacks.
      def self.replayable?(request : ::HTTP::Request) : Bool
        return false unless request.body.nil?
        request.method.in?("GET", "HEAD", "OPTIONS", "TRACE") ||
          request.headers.has_key?("Idempotency-Key") || request.headers.has_key?("X-Idempotency-Key")
      end

      # Sends *request* and returns the response head: status, header
      # fields, and the coded body still to read from `body_io`. Every read
      # and write, the body's included, is bounded by *clock*.
      #
      # Only transport failures are handled here. A connection that served
      # earlier requests may have been closed by the server meanwhile; when
      # it fails before any response arrives and *request* is replayable
      # (`HTTP1Session.replayable?`, the rule of stdlib's `HTTP::Request#replayable?`), this raises
      # `UnusableConnectionError` so the client sends it again on a new
      # connection. A wait the clock does not allow raises `TimeoutError`;
      # any other failure, `ConnectionLostError`.
      def send_request(request : ::HTTP::Request, clock : RequestClock) : ::HTTP::Client::Response
        raise UnusableConnectionError.new("The HTTP/1.1 connection is closed") unless usable?
        is_reused = @exchange_count > 0
        @exchange_count += 1
        clocked_io = ClockedIO.new(@socket, clock)
        response = begin
          request.to_io(clocked_io)
          clocked_io.flush
          ::HTTP::Client::Response.from_io?(clocked_io, ignore_body: request.ignore_body?, decompress: false) { |head| head }
        rescue error : Client::Error
          close
          raise error
        rescue error : IO::Error
          close
          if is_reused && self.class.replayable?(request)
            raise UnusableConnectionError.new("The reused HTTP/1.1 connection failed: #{error.message}")
          end
          raise ConnectionLostError.new("The HTTP/1.1 connection failed: #{error.message}", cause: error)
        end
        unless response
          close
          raise UnusableConnectionError.new("The server had closed the reused HTTP/1.1 connection") if is_reused && self.class.replayable?(request)
          raise ConnectionLostError.new("The server closed the HTTP/1.1 connection before it answered")
        end
        response
      end

      # Ends the session from another fiber than the one using it: shuts
      # both directions of the TCP connection down, which wakes the owner's
      # read or write at once, and leaves closing the socket to the owner.
      # It never waits, not even on a TLS socket's write lock.
      def shut_down : Nil
        @is_usable.set(false)
        return unless @is_open.get
        Client.shut_down_reading(@tcp_socket)
        Client.shut_down_writing(@tcp_socket)
      end

      # Closes the connection. Called by the request that owns it, or for
      # an idle session; the first caller closes the socket.
      def close : Nil
        @is_usable.set(false)
        return unless @is_open.swap(false)
        Client.shut_down_reading(@tcp_socket)
        @socket.close
      rescue error : IO::Error
        Log.debug { "HTTP/1.1 client connection close: #{error.message}" }
      end
    end
  end
end
