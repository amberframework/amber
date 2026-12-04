module Amber::HTTP2
  class Client
    # The HTTP version a connection speaks, as `Client#protocol` reports it.
    enum Protocol
      # HTTP/1.1: the server picked `http/1.1` in TLS ALPN, or picked
      # nothing, or a plaintext client was not asked for h2c.
      HTTP1_1
      # HTTP/2: the server picked `h2` in TLS ALPN, or a plaintext client
      # was asked for h2c (prior knowledge).
      HTTP2
    end
  end
end
