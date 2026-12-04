module Amber::HTTP2
  class Client
    # A connection being opened. While the protocol is unknown or HTTP/2,
    # requests that need a connection wait for this one instead of opening
    # their own, so concurrent first requests share one HTTP/2 connection.
    # The client's connection lock is not held while it is opened.
    class PendingDial
      # The `Client#close` count when the dial started; a dial that a
      # `close` overtook is closed instead of kept.
      getter generation : Int32
      # Why the dial failed, once it has.
      getter failure : Exception? = nil

      # Whether the dial counts toward `Client#max_http1_connections`: set
      # when the dial is created, under the client's connection lock, so
      # the dial is taken off the count only if it was put on it.
      getter? is_counted_toward_http1_cap : Bool

      @done = Channel(Nil).new

      def initialize(@generation : Int32, *, @is_counted_toward_http1_cap : Bool)
      end

      # Waits until the dial has finished.
      def wait : Nil
        @done.receive?
      end

      # Marks the dial finished, with *failure* when it failed, and wakes
      # every waiter.
      def finish(failure : Exception? = nil) : Nil
        @failure = failure
        @done.close
      end
    end
  end
end
