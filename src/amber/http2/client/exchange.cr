module Amber::HTTP2
  class Client
    # A request sent on an HTTP/2 connection whose response's header block
    # has arrived: from here on it is never sent again.
    record HTTP2Exchange, connection : Connection, stream : Stream, list_of_response_headers : Array(HPACK::Header)

    # A request sent on an HTTP/1.1 connection whose response head (status
    # line and header fields) has arrived; the body is still to read.
    record HTTP1Exchange, session : HTTP1Session, response : ::HTTP::Client::Response
  end
end
