require "http/request"

# What an HTTP/2 request adds to stdlib's request: the `:protocol` of an
# extended CONNECT (RFC 8441), which `Amber::HTTP2::Stream` sets.
class HTTP::Request
  # The `:protocol` pseudo-header of an HTTP/2 extended CONNECT request
  # (RFC 8441), such as `"websocket"`: the protocol the request's stream
  # carries once the server answers 2xx. Nil for every other request.
  getter extended_connect_protocol : String? = nil

  # :nodoc:
  # Set by `Amber::HTTP2::Stream` from the request's header fields only.
  def extended_connect_protocol=(@extended_connect_protocol : String?) : String?
  end

  # Whether this request opens a WebSocket over HTTP/2 (RFC 8441 section
  # 5): a CONNECT whose `:protocol` is `websocket`. It reaches the same
  # socket routes an HTTP/1.1 Upgrade does.
  def opens_websocket_over_http2? : Bool
    protocol = @extended_connect_protocol
    return false unless protocol && @method == "CONNECT"

    protocol.compare("websocket", case_insensitive: true) == 0
  end
end
