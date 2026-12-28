module Amber::HTTP2
  class Client
    # :nodoc:
    # One request's watch on its caller's `abandon:` signal (`Client#exec`).
    # A fiber waits for the signal (a send, or the channel closed) until the
    # request finishes. When it comes, the request is marked abandoned and
    # whatever it waits on ends at once: the HTTP/1.1 connection it runs on
    # is shut down, which wakes its read or write, so the request closes
    # that connection and gives its place under the cap back; its HTTP/2
    # stream is released, which resets it with CANCEL; a request waiting in
    # line for an HTTP/1.1 connection leaves the line, and one waiting for a
    # connection being opened leaves that dial (`abandoned_signal`).
    #
    # The request attaches what it runs on as it gets it and detaches it
    # before giving it back, both under the same lock the watch takes, so
    # the watch never shuts down a connection another request has taken.
    class RequestAbandonment
      # Closed once the request is abandoned.
      getter abandoned_signal = Channel(Nil).new

      @lock = Mutex.new
      @is_abandoned = false
      @http1_session : HTTP1Session? = nil
      @http2_connection : Connection? = nil
      @http2_stream : Stream? = nil
      @finished_signal = Channel(Nil).new

      def initialize(abandon : Channel(Nil))
        spawn(name: "HTTP/2 client abandon watch") { watch(abandon) }
      end

      # Whether the caller abandoned the request.
      def abandoned? : Bool
        @lock.synchronize { @is_abandoned }
      end

      # Records *session* as the connection the request runs on. When the
      # request is already abandoned the session is shut down at once, so
      # the request's next read or write fails and it closes the session.
      def attach(session : HTTP1Session) : Nil
        @lock.synchronize do
          @http1_session = session
          session.shut_down if @is_abandoned
        end
      end

      # Records *stream* of *connection* as the stream the request runs on.
      # When the request is already abandoned the stream is released at
      # once.
      def attach(connection : Connection, stream : Stream) : Nil
        @lock.synchronize do
          @http2_connection = connection
          @http2_stream = stream
          connection.release(stream) if @is_abandoned
        end
      end

      # Forgets the connection or stream the request ran on, before the
      # request gives it back; an abandon after this touches neither.
      def detach : Nil
        @lock.synchronize do
          @http1_session = nil
          @http2_connection = nil
          @http2_stream = nil
        end
      end

      # Ends the watch; called once the request is over, whatever ended it.
      def finish : Nil
        detach
        @finished_signal.close
      end

      private def watch(abandon : Channel(Nil)) : Nil
        select
        when abandon.receive?
          abandon_request
        when @finished_signal.receive?
        end
      end

      # Marks the request abandoned and ends what it waits on. Shutting a
      # session down and releasing a stream never wait on the peer, so both
      # run under the lock.
      private def abandon_request : Nil
        @lock.synchronize do
          @is_abandoned = true
          @http1_session.try &.shut_down
          connection = @http2_connection
          stream = @http2_stream
          connection.release(stream) if connection && stream
        end
        @abandoned_signal.close
      end
    end
  end
end
