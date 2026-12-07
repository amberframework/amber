# HTTP/2 for Amber's server (RFC 9113), on the Mica shard's protocol core.
#
# `Amber::HTTP2::DualProtocolServer` is the `HTTP::Server` that `Amber::Server`
# starts: it serves HTTP/2 to clients that pick `h2` in TLS ALPN and to
# plaintext clients that open with the HTTP/2 preface (prior-knowledge h2c),
# and hands every other connection to the stdlib HTTP/1.1 processor, as
# before. Each HTTP/2 request reaches the app's handler as an ordinary
# `HTTP::Server::Context`, so pipes and controllers work unchanged.
#
# `Mica::HTTP2::Connection`, from the Mica shard (`require "mica/http2"`),
# owns the protocol: frames, HPACK, stream states, SETTINGS and flow-control
# windows. Amber owns the I/O around it: one reader fiber per connection, a
# writer fiber only while frames wait to be written, one watchdog fiber for
# every connection of the process (`DeadlineWatchdog`), one handler fiber per
# request, the timeouts and the graceful drain. See `ServeConnection`.
#
# Settings live in `server.http2` (`Amber::Configuration::HTTP2Config`).
#
# `Amber::HTTP2::Client` is the other side: an HTTP client for one origin,
# shaped like stdlib `HTTP::Client`, that speaks HTTP/2 over TLS (ALPN
# `h2`, with `require "amber/tls"`) or h2c, and HTTP/1.1 otherwise.
require "http/server"
require "mica/http2"
require "./http2/connection_policy"
require "./http2/stream_closed_error"
require "./http2/extended_connect_request"
require "./http2/checked_header_fields"
require "./server/tcp_socket_under"
require "./server/peer_presence"
require "./http2/busy_lock_protection"
require "./http2/request_body"
require "./http2/stream_response"
require "./http2/response_pool"
require "./http2/read_buffer"
require "./http2/buffer_pool"
require "./http2/plaintext_wait"
require "./http2/stream"
require "./http2/stream_tunnel"
require "./http2/deadline_watchdog"
require "./http2/inline_tunnel_sweep"
require "./http2/serve_connection"
require "./http2/preface_detection"
require "./http2/replayed_io"
require "./http2/dual_protocol_server"
require "./http2/client"

module Amber::HTTP2
  Log = ::Log.for(self)
end
