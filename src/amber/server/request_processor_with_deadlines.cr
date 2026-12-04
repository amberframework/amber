require "http/server"
require "./connection_with_deadlines"

module Amber
  class Server
    # The HTTP/1.1 processor `HTTPServerWithConnectionLimits` runs when a
    # read or write timeout is set. For each connection it reads through a
    # `ConnectionWithDeadlines` and wraps the app's handler in an
    # `ApplyConnectionDeadlines` that knows that connection, so the phases
    # follow each request without any state shared between connections.
    #
    # It subclasses stdlib's `HTTP::Server::RequestProcessor` and leaves its
    # request loop as it is: each connection gets its own processor, with
    # the server's request line and header limits.
    class RequestProcessorWithDeadlines < HTTP::Server::RequestProcessor
      def initialize(@app_handler : HTTP::Handler, @timeouts : ConnectionTimeouts)
        super(@app_handler)
      end

      # Whether the server has asked its processor to stop (`HTTP::Server#close`).
      def closing? : Bool
        @wants_close
      end

      def process(io : IO) : Nil
        connection = ConnectionWithDeadlines.new(io, @timeouts)
        processor = HTTP::Server::RequestProcessor.new(ApplyConnectionDeadlines.new(@app_handler, connection, self))
        processor.max_request_line_size = max_request_line_size
        processor.max_headers_size = max_headers_size
        processor.process(connection)
      end

      # Wraps the app's handler for one connection: while the app handles a
      # request, body reads wait at most the request head timeout; once it
      # has answered, the connection waits for its next request, or, when
      # the app upgraded it, reads with no timeout.
      class ApplyConnectionDeadlines
        include HTTP::Handler

        def initialize(@app_handler : HTTP::Handler, @connection : ConnectionWithDeadlines,
                       @processor : RequestProcessorWithDeadlines)
        end

        def call(context : HTTP::Server::Context) : Nil
          @connection.start_handling_request
          client_stopped_reading = false
          begin
            @app_handler.call(context)
          rescue error : HTTP::Server::ClientError
            # A write failed or timed out: the client is gone or stopped
            # reading, so this connection serves no further request.
            client_stopped_reading = true
            raise error
          ensure
            hand_over_connection(context.response, client_stopped_reading)
          end
        end

        private def hand_over_connection(response : HTTP::Server::Response, client_stopped_reading : Bool) : Nil
          if upgrade_handler = response.upgrade_handler
            connection = @connection
            response.upgrade_handler = ->(io : IO) do
              connection.stop_read_timeouts
              upgrade_handler.call(io)
            end
          else
            @connection.await_next_request
            # A closing server, or a client that stopped reading, gets no
            # further request served on this connection.
            response.headers["Connection"] = "close" if client_stopped_reading || @processor.closing?
          end
        end
      end
    end
  end
end
