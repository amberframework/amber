module Amber::HTTP2
  # Raised by a request body read or a response write whose stream the
  # client reset, or whose connection closed. `HTTP::Server` treats an
  # `IO::Error` as the client going away, and so does `Stream#serve`.
  class StreamClosedError < IO::Error
  end
end
