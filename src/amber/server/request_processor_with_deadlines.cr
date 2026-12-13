require "http/server"
require "./request_server_body"
require "./connection_reaper"
require "./connection_with_deadlines"
require "./request_loop"
require "./tcp_socket_under"
require "./peer_presence"

module Amber
  class Server
    # The HTTP/1.1 processor `Amber::HTTP2::DualProtocolServer` runs when any
    # connection timeout is set, as it is by default. For each connection it finds the
    # connection's `ConnectionDeadline` (registered at accept), reads and
    # writes through a `ConnectionWithDeadlines`, and wraps the app's handler
    # in an `ApplyConnectionDeadlines` that moves the deadline's state as
    # each request is read, handled and answered. The `ConnectionReaper`
    # closes connections past their deadline.
    #
    # Each connection gets its own `RequestLoop` (stdlib's processor before
    # Crystal 1.22), with the server's request line and header limits and,
    # when `server.request_slots` is on, the server's slot pool. Both entry points
    # are overridden, because Crystal 1.20 and 1.21 call
    # `process(input, output)` and Crystal 1.22 calls `process(io)`.
    class RequestProcessorWithDeadlines < HTTP::Server::RequestProcessor
      @shutdown = HTTP1Shutdown.new

      def initialize(@app_handler : HTTP::Handler, @reaper : ConnectionReaper,
                     @request_slot_pool : RequestSlotPool? = nil,
                     @buffer_bytesize : Int32 = IO::DEFAULT_BUFFER_SIZE)
        super(@app_handler)
      end

      # Signals the live connections before the server stops its processor.
      def close : Nil
        @shutdown.request
        super
      end

      # Whether the server has asked its processor to stop (`HTTP::Server#close`).
      def closing? : Bool
        @shutdown.requested?
      end

      # Crystal 1.22 and later.
      def process(io : IO) : Nil
        serve_with_deadlines(io)
      end

      # Crystal 1.20 and 1.21 (`handle_client` calls `process(io, io)`).
      def process(input : IO, output : IO) : Nil
        if input.same?(output)
          serve_with_deadlines(input)
        else
          serve_with_deadlines(IO::Stapled.new(input, output))
        end
      end

      # A connection the server did not register at accept (an IO wrapped
      # after accept, or a separate input and output) is registered here for
      # its lifetime. Once the reaper has shut a connection down, the errors
      # its reads and writes raise end it quietly: the reaper has logged it.
      private def serve_with_deadlines(io : IO) : Nil
        registered_deadline = nil
        deadline = @reaper.deadline_for(accepted_io(io)) || (registered_deadline = @reaper.register(io, io))
        begin
          peer_presence = PeerPresence.new(TCPSocketUnder.find(accepted_io(io)))
          process_with(deadline, ConnectionWithDeadlines.new(io, deadline), peer_presence)
        rescue error : HTTP::Server::ClientError | IO::Error
          raise error unless deadline.expired?
        ensure
          @reaper.unregister(io) if registered_deadline
        end
      end

      private def process_with(deadline : ConnectionDeadline, connection : ConnectionWithDeadlines, peer_presence : PeerPresence) : Nil
        processor = request_loop_for(ApplyConnectionDeadlines.new(@app_handler, deadline, self, peer_presence))
        processor.max_request_line_size = max_request_line_size
        processor.max_headers_size = max_headers_size
        {% if HTTP::Server::RequestProcessor.methods.any? { |method| method.name == "process" && method.args.size == 1 } %}
          processor.process(connection)
        {% else %}
          processor.process(connection, connection)
        {% end %}
      end

      # Amber's loop for one connection; stdlib's processor before Crystal 1.22.
      private def request_loop_for(handler : HTTP::Handler) : HTTP::Server::RequestProcessor
        {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
          RequestLoop.new(handler, @request_slot_pool, @buffer_bytesize, shutdown: @shutdown)
        {% else %}
          HTTP::Server::RequestProcessor.new(handler)
        {% end %}
      end

      # The IO as the server accepted it, under the replay of bytes read
      # while detecting HTTP/2.
      private def accepted_io(io : IO) : IO
        io.is_a?(Amber::HTTP2::ReplayedIO) ? io.io : io
      end

      # Wraps the app's handler for one connection: while the app works on a
      # request its body is read under the body deadline and its response is
      # written under the write deadline; once it has answered, the
      # connection waits for its next request, or, when the app upgraded it,
      # has no deadline from this layer. Each request carries the
      # connection's `PeerPresence` (`HTTP::Request#peer_presence`).
      class ApplyConnectionDeadlines
        include HTTP::Handler

        def initialize(@app_handler : HTTP::Handler, @deadline : ConnectionDeadline,
                       @processor : RequestProcessorWithDeadlines, @peer_presence : PeerPresence)
        end

        def call(context : HTTP::Server::Context) : Nil
          @deadline.start_handling_request
          context.request.peer_presence = @peer_presence
          # Remember the body the server built before wrapping it, so it can
          # be put back after the request (HTTP::Request#restore_server_body).
          context.request.record_server_body
          if status = context.request.misread_framing_refusal
            refuse_and_close(context.response, status)
            return
          end
          if web_socket_upgrade_with_a_body?(context.request)
            refuse_and_close(context.response, HTTP::Status::BAD_REQUEST)
            return
          end
          body_with_deadline = nil
          if body = context.request.body
            body_with_deadline = RequestBodyWithDeadline.new(body, @deadline)
            context.request.body = body_with_deadline
          end
          client_stopped_reading = false
          begin
            @app_handler.call(context)
          rescue error : HTTP::Server::ClientError
            # A write failed: the client is gone or the response deadline
            # passed, so this connection serves no further request.
            client_stopped_reading = true
            raise error
          ensure
            context.request.restore_server_body
            body_read_failed = body_with_deadline.try(&.read_failed?) || false
            hand_over_connection(context, client_stopped_reading || body_read_failed, body_read_failed)
          end
        end

        # RFC 6455's opening handshake is a GET with no body. An upgrade
        # request that has one would have the server skip that body before
        # the handoff, with no deadline, so it is refused instead. The body
        # is judged as stdlib built it, not from the header text: chunked,
        # any declared length above 0 (a repeated `Content-Length` included),
        # or a compressed body.
        private def web_socket_upgrade_with_a_body?(request : HTTP::Request) : Bool
          upgrade = request.headers["Upgrade"]?
          return false unless upgrade && upgrade.compare("websocket", case_insensitive: true) == 0

          body = request.body
          # `RequestLoop` hands the app a retirable wrapper; the check judges
          # the body stdlib built.
          body = body.wrapped_body if body.is_a?(RetirableRequestBody)
          case body
          when Nil                      then false
          when HTTP::FixedLengthContent then body.read_remaining > 0
          else                               true
          end
        end

        # Written out instead of `respond_with_status`, which resets the
        # response and would drop `Connection: close`: the server's loop would
        # then keep the connection after a compressed body (Crystal before
        # 1.21.1) and read the unread bytes as the next request.
        private def refuse_and_close(response : HTTP::Server::Response, status : HTTP::Status) : Nil
          @deadline.await_next_request
          response.status = status
          response.headers["Connection"] = "close"
          response.content_type = "text/plain"
          response.print("#{status.code} #{status.description}\n")
        end

        # The upgrade handler that runs instead of the app's after a failed
        # body read: it closes the connection.
        private CLOSE_INSTEAD_OF_UPGRADE = ->(io : IO) : Nil { io.close }

        # *upgrade_handler*, run once the connection's deadline has handed
        # the connection off.
        private def hand_off_before(upgrade_handler : IO ->) : IO ->
          deadline = @deadline
          ->(io : IO) do
            deadline.hand_off
            upgrade_handler.call(io)
          end
        end

        private def hand_over_connection(context : HTTP::Server::Context, ends_the_connection : Bool, body_read_failed : Bool) : Nil
          response = context.response
          if upgrade_handler = response.upgrade_handler
            # A body whose read failed may have stopped anywhere in its
            # framing, so the connection is closed instead of handed to the
            # upgrade handler. On Crystal 1.22 and later `RequestLoop` already
            # stops before the upgrade; the stdlib loop before 1.22 does not.
            response.upgrade_handler = body_read_failed ? CLOSE_INSTEAD_OF_UPGRADE : hand_off_before(upgrade_handler)
          else
            @deadline.await_next_request
            # A closing server, a client that stopped reading, or a request
            # whose body read failed gets no further request served on this
            # connection. Nor does one whose body the server inflated (Crystal
            # before 1.21.1): its loop cannot tell whether such a body was
            # read to its end. A flush may have committed keep-alive before
            # shutdown. Mark the slot even when the wire headers are final.
            if ends_the_connection || @processor.closing? || context.request.server_body_inflated?
              {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
                if response.is_a?(SlotResponse)
                  # The slot merges close with the handler's field names
                  # at commitment, or stops reuse after an earlier flush.
                  response.close_after_response
                  return
                end
              {% end %}
              response.headers["Connection"] = "close"
            end
          end
        end
      end
    end
  end
end
