module Amber::HTTP2
  class Client
    # One HTTP/1.1 connection of a `Client`: the TLS connection whose server
    # picked `http/1.1` (or nothing) in ALPN, or a plaintext connection the
    # client was not asked to speak h2c on. Requests go out one at a time,
    # in order, through stdlib's HTTP/1.1 codec (`HTTP::Request#to_io` and
    # `HTTP::Client::Response.from_io?`), and the connection is kept alive
    # between them as the server allows.
    class HTTP1Session
      @lock = Mutex.new
      @is_usable = true
      @exchange_count = 0

      def initialize(@socket : IO, read_timeout : Time::Span, write_timeout : Time::Span)
        socket = @socket
        socket.read_timeout = read_timeout if socket.responds_to?(:read_timeout=)
        socket.write_timeout = write_timeout if socket.responds_to?(:write_timeout=)
      end

      # Whether another request may use this connection.
      def usable? : Bool
        @lock.synchronize { @is_usable }
      end

      # Sends *request* and yields the response, whose `body_io` is the
      # coded body as the server sent it. Once the block returns, what is
      # left of the body is skipped, so the next request starts clean, and
      # the connection is closed when the server asked for that.
      #
      # A connection that served earlier requests may have been closed by
      # the server meanwhile; when it fails before any response arrives and
      # *request* is replayable (stdlib's `HTTP::Request#replayable?`), this
      # raises `UnusableConnectionError` so the client sends it again on a
      # new connection.
      def exec(request : ::HTTP::Request, &)
        @lock.synchronize do
          raise UnusableConnectionError.new("The HTTP/1.1 connection is closed") unless @is_usable
          is_reused = @exchange_count > 0
          @exchange_count += 1
          has_response = false
          begin
            request.to_io(@socket)
            @socket.flush
            ::HTTP::Client::Response.from_io?(@socket, ignore_body: request.ignore_body?, decompress: false) do |response|
              unless response
                raise ConnectionLostError.new("The server closed the HTTP/1.1 connection before it answered")
              end
              has_response = true
              begin
                return yield response
              ensure
                finish(response)
              end
            end
            raise ConnectionLostError.new("The server closed the HTTP/1.1 connection before it answered")
          rescue error : IO::Error
            mark_unusable
            if is_reused && !has_response && request.replayable? && !error.is_a?(TimeoutError | IO::TimeoutError)
              raise UnusableConnectionError.new("The reused HTTP/1.1 connection failed: #{error.message}")
            end
            raise error.is_a?(Error) ? error : ConnectionLostError.new("The HTTP/1.1 connection failed: #{error.message}", cause: error)
          end
        end
      end

      # Closes the connection.
      def close : Nil
        @lock.synchronize { mark_unusable }
      end

      # Skips what is left of the body, so the next response starts at its
      # status line, or gives the connection up when that fails or the
      # server closes it. Runs under the lock.
      private def finish(response : ::HTTP::Client::Response) : Nil
        if body_io = response.body_io?
          begin
            body_io.skip_to_end
          rescue error : IO::Error
            Log.debug { "HTTP/1.1 client connection: the body could not be skipped: #{error.message}" }
            mark_unusable
          end
        end
        mark_unusable unless response.keep_alive?
      end

      # Runs under the lock.
      private def mark_unusable : Nil
        return unless @is_usable
        @is_usable = false
        @socket.close
      rescue error : IO::Error
        Log.debug { "HTTP/1.1 client connection close: #{error.message}" }
      end
    end
  end
end
