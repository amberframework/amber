module Amber::HTTP2
  class Client
    # The response `Client` returns and yields: an `HTTP::Client::Response`
    # that also tells whether its request went out more than once.
    #
    # ```
    # response = client.get("/status")
    # response.was_retried? # => false
    # ```
    #
    # A request is sent again only when the server refused it unprocessed
    # (REFUSED_STREAM, or above a GOAWAY's last stream id) or a reused
    # HTTP/1.1 connection turned out closed before any response byte (see
    # `Client`); a proxy reads `#was_retried?` to count such retries or to
    # mark the answer it passes on.
    class Response < ::HTTP::Client::Response
      # Whether the request went out more than once before this response.
      getter? was_retried : Bool = false

      def initialize(status : ::HTTP::Status, body : String? = nil, headers : ::HTTP::Headers = ::HTTP::Headers.new,
                     status_message : String? = nil, version : String = "HTTP/1.1", body_io : IO? = nil,
                     *, @was_retried : Bool = false)
        super(status, body, headers, status_message, version, body_io)
      end
    end
  end
end
