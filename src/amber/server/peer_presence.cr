require "http/request"
require "socket"

module Amber
  class Server
    # Tells a handler whether the client that sent its request is still
    # there, while the handler waits on something else (an upstream, a
    # slow query) and reads nothing from the client. A proxy uses it to give
    # up on an upstream request, and the slots it holds, as soon as its
    # visitor has gone (`HTTP::Request#peer_presence`).
    #
    # The client is gone when its TCP connection is closing or closed: the
    # client closed it (CLOSE_WAIT, after its FIN) or reset it (CLOSED), or
    # the server shut it down (a reaper past its deadline; FIN_WAIT,
    # CLOSING, LAST_ACK, TIME_WAIT). Every other state reads as present,
    # SYN_RECV included: a listener with TCP Fast Open can accept a socket
    # in that state that already carries its request. The kernel's own
    # connection state says so whatever waits unread in the receive queue,
    # which a `MSG_PEEK` probe cannot: a client that sent a pipelined
    # request, or a TLS close_notify, and then closed still reads as gone.
    # The state comes from `getsockopt(2)`: `TCP_INFO` on Linux,
    # `TCP_CONNECTION_INFO` on macOS. Elsewhere, or on a socket that is not
    # TCP (a Unix socket), the state is unknown and the client never reads
    # as gone.
    #
    # A client that half-closes (shuts down its writing side and waits for
    # the response) reads as gone by default, as nginx treats it by default
    # (`proxy_ignore_client_abort off`); HAProxy serves such a client unless
    # `option abortonclose` is set. To serve half-closing clients, pass
    # `counts_half_close_as_gone: false` to `gone?` or `watch`. The server
    # cannot tell a half-close from a full close by the TCP state (both are
    # CLOSE_WAIT), so with that keyword a client that closed reads as gone
    # only once its connection is reset, usually when the server next
    # writes to it.
    #
    # Over HTTP/2 the request's stream counts as well: a stream the client
    # reset (RST_STREAM), or one that ended with its connection, is gone
    # while the TCP connection stays up for the other streams.
    #
    # ```
    # if peer_presence = context.request.peer_presence
    #   peer_presence.watch do |gone_signal|
    #     upstream_client.exec(upstream_request, abandon: gone_signal)
    #   end
    # end
    # ```
    class PeerPresence
      # How often `watch` looks at the connection's state.
      DEFAULT_POLL_INTERVAL = 250.milliseconds

      # `getsockopt(2)` option that reports the TCP state: `TCP_INFO` (11)
      # on Linux, `TCP_CONNECTION_INFO` (0x106) on macOS. Both structs begin
      # with the state as one byte.
      TCP_STATE_OPTION = {% if flag?(:linux) %} 11 {% else %} 0x106 {% end %}

      # The ESTABLISHED state as that option reports it: Linux numbers it 1
      # (`TCP_ESTABLISHED`), macOS 4 (`TCPS_ESTABLISHED`).
      TCP_ESTABLISHED_STATE = {% if flag?(:linux) %} 1_u8 {% else %} 4_u8 {% end %}

      # The CLOSE_WAIT state (the client's FIN came, the server has not
      # closed): Linux numbers it 8 (`TCP_CLOSE_WAIT`), macOS 5
      # (`TCPS_CLOSE_WAIT`). A half-closed client is in it.
      TCP_CLOSE_WAIT_STATE = {% if flag?(:linux) %} 8_u8 {% else %} 5_u8 {% end %}

      # The states in which the connection is closing or closed, so the
      # client has gone. Linux (`include/net/tcp_states.h`): FIN_WAIT1 4,
      # FIN_WAIT2 5, TIME_WAIT 6, CLOSE 7, CLOSE_WAIT 8, LAST_ACK 9,
      # CLOSING 11. macOS (`netinet/tcp_fsm.h`): CLOSED 0, CLOSE_WAIT 5,
      # FIN_WAIT_1 6, CLOSING 7, LAST_ACK 8, FIN_WAIT_2 9, TIME_WAIT 10.
      LIST_OF_TCP_ENDED_STATES = {% if flag?(:linux) %} {4_u8, 5_u8, 6_u8, 7_u8, 8_u8, 9_u8, 11_u8} {% else %} {0_u8, 5_u8, 6_u8, 7_u8, 8_u8, 9_u8, 10_u8} {% end %}

      # Bytes of the TCP state struct read; the kernel copies at most this
      # many, and only the first is used.
      TCP_STATE_STRUCT_BYTESIZE = 256

      # *tcp_socket* is the TCP connection under the request (see
      # `TCPSocketUnder`); *stream* is the request's HTTP/2 stream, for a
      # request that came over HTTP/2.
      def initialize(@tcp_socket : IO, @stream : Amber::HTTP2::Stream? = nil)
      end

      # Whether the client has gone: its HTTP/2 stream was reset, or its TCP
      # connection is closing or closed. A half-closed client counts as gone
      # unless *counts_half_close_as_gone* is false (see the class comment).
      # Never waits and reads nothing from the connection.
      def gone?(*, counts_half_close_as_gone : Bool = true) : Bool
        stream = @stream
        return true if stream && stream.was_reset?
        PeerPresence.tcp_connection_ended?(@tcp_socket, counts_half_close_as_gone: counts_half_close_as_gone)
      end

      # Yields a channel that is closed once the client has gone (`gone?`
      # with *counts_half_close_as_gone*), checking every *poll_interval*
      # while the block runs, and returns the block's value. The checks stop
      # when the block returns. Hand the channel to
      # `Amber::HTTP2::Client#exec` as its `abandon:` signal, or select on
      # it (`receive?` returns nil once it is closed).
      def watch(poll_interval : Time::Span = DEFAULT_POLL_INTERVAL, *, counts_half_close_as_gone : Bool = true,
                & : Channel(Nil) -> T) : T forall T
        gone_signal = Channel(Nil).new
        finished_signal = Channel(Nil).new
        spawn(name: "peer presence watch") do
          close_when_gone(gone_signal, finished_signal, poll_interval, counts_half_close_as_gone)
        end
        begin
          yield gone_signal
        ensure
          finished_signal.close
        end
      end

      # Whether the TCP connection *socket* is closing or closed (see the
      # class comment). False when the state cannot be read: a socket that
      # is not TCP, or a platform without the option.
      def self.tcp_connection_ended?(socket : IO, *, counts_half_close_as_gone : Bool = true) : Bool
        return false unless socket.is_a?(Socket)
        return true if socket.closed?
        state = tcp_state_of(socket)
        return false unless state
        tcp_state_means_ended?(state, counts_half_close_as_gone: counts_half_close_as_gone)
      end

      # Whether the TCP state byte *state*, as this platform numbers it,
      # means the connection is closing or closed (`LIST_OF_TCP_ENDED_STATES`).
      # CLOSE_WAIT counts only when *counts_half_close_as_gone* is true.
      def self.tcp_state_means_ended?(state : UInt8, *, counts_half_close_as_gone : Bool = true) : Bool
        return false if state == TCP_CLOSE_WAIT_STATE && !counts_half_close_as_gone
        LIST_OF_TCP_ENDED_STATES.includes?(state)
      end

      # The TCP state byte of *socket*, or nil when it cannot be read.
      def self.tcp_state_of(socket : Socket) : UInt8?
        {% if flag?(:linux) || flag?(:darwin) %}
          buffer = uninitialized UInt8[TCP_STATE_STRUCT_BYTESIZE]
          bytesize = LibC::SocklenT.new(TCP_STATE_STRUCT_BYTESIZE)
          result = LibC.getsockopt(socket.fd, LibC::IPPROTO_TCP, TCP_STATE_OPTION, buffer.to_unsafe.as(Void*), pointerof(bytesize))
          return nil unless result == 0 && bytesize > 0
          buffer[0]
        {% else %}
          nil
        {% end %}
      end

      private def close_when_gone(gone_signal : Channel(Nil), finished_signal : Channel(Nil), poll_interval : Time::Span,
                                  counts_half_close_as_gone : Bool) : Nil
        loop do
          select
          when finished_signal.receive?
            return
          when timeout(poll_interval)
            if gone?(counts_half_close_as_gone: counts_half_close_as_gone)
              gone_signal.close
              return
            end
          end
        end
      end
    end
  end
end

# What Amber's server adds to stdlib's request: whether its client is still
# there (`Amber::Server::PeerPresence`).
class HTTP::Request
  # The presence of the client that sent this request: set for every
  # HTTP/2 request, and for HTTP/1.1 requests on a server with connection
  # timeouts (`Amber::Server::HTTPServerWithConnectionLimits`, the server Amber
  # starts whenever a timeout is set). Nil otherwise.
  getter peer_presence : Amber::Server::PeerPresence? = nil

  # :nodoc:
  # Set by Amber's server as it reads the request.
  def peer_presence=(@peer_presence : Amber::Server::PeerPresence?) : Amber::Server::PeerPresence?
  end
end
