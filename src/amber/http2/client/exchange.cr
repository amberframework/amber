module Amber::HTTP2
  class Client
    # A request sent on an HTTP/2 connection whose response's header block
    # has arrived: from here on it is never sent again. *was_retried* is
    # true when the request went out more than once before this answer.
    record HTTP2Exchange, connection : Connection, stream : Stream, list_of_response_headers : Array(HPACK::Header),
      was_retried : Bool do
      # Whether the request went out more than once before this answer.
      def was_retried? : Bool
        @was_retried
      end
    end

    # A request sent on an HTTP/1.1 connection whose response head (status
    # line and header fields) has arrived; the body is still to read.
    # *was_retried* is true when the request went out more than once before
    # this answer.
    record HTTP1Exchange, session : HTTP1Session, response : ::HTTP::Client::Response, was_retried : Bool do
      # Whether the request went out more than once before this answer.
      def was_retried? : Bool
        @was_retried
      end
    end
  end
end
