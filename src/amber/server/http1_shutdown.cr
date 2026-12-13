module Amber
  # Keeps shutdown state independent of the lifetime of response buffers.
  class Server
    # Shares the server's shutdown decision with each HTTP/1 connection.
    # A retained response can observe this flag without holding the handler,
    # the processor or the connection open.
    # :nodoc:
    class HTTP1Shutdown
      @requested = Atomic(Bool).new(false)

      # Makes shutdown visible to active writers and subsequent request loops.
      def request : Nil
        @requested.set(true)
      end

      # Returns whether the server has asked to end its HTTP/1 connections.
      def requested? : Bool
        @requested.get
      end
    end
  end
end
