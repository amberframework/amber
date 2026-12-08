module Amber
  class Server
    # The request body `RequestLoop` hands the app, wrapping stdlib's. At the
    # end of the request it is retired, and later reads raise `IO::Error`
    # instead of reaching stdlib's body, which answers `Expect:
    # 100-continue` by writing `100 Continue` to the connection (design
    # S4b): a fiber that kept the body cannot put those bytes into the next
    # response.
    #
    # On Crystal 1.22 and later, `RequestLoop` hands the app this type whether
    # request slots are on or off, and `BuildHTTPServer` wraps it inside
    # `Amber::Server::RequestBodyWithDeadline` whenever any HTTP/1.1 connection
    # timeout is set, which is the default. Code that branches on the stdlib
    # body type unwraps `RequestBodyWithDeadline#body` first and then
    # `#wrapped_body`:
    #
    # ```
    # body = context.request.body
    # body = body.body if body.is_a?(Amber::Server::RequestBodyWithDeadline)
    # body = body.wrapped_body if body.is_a?(Amber::Server::RetirableRequestBody)
    # body.is_a?(HTTP::FixedLengthContent)
    # ```
    class RetirableRequestBody < IO
      # The body as stdlib's request parser built it.
      getter wrapped_body : IO

      @retired = Atomic(Bool).new(false)

      def initialize(@wrapped_body : IO)
      end

      # Whether the body's request has finished.
      def retired? : Bool
        @retired.get
      end

      # Ends the body's use: later reads, peeks and skips raise `IO::Error`.
      def retire : Nil
        @retired.set(true)
      end

      def read(slice : Bytes) : Int32
        check_not_retired
        @wrapped_body.read(slice)
      end

      def peek : Bytes?
        check_not_retired
        @wrapped_body.peek
      end

      def skip(bytes_count : Int) : Nil
        check_not_retired
        @wrapped_body.skip(bytes_count)
      end

      def skip_to_end : Nil
        check_not_retired
        @wrapped_body.skip_to_end
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("Can't write to a request body")
      end

      def close : Nil
        @wrapped_body.close
      end

      def closed? : Bool
        @wrapped_body.closed?
      end

      private def check_not_retired : Nil
        raise IO::Error.new("Closed stream: this request body's request has finished") if retired?
      end
    end
  end
end
