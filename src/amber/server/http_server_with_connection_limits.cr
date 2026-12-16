require "../http2"

module Amber
  class Server
    # An `Amber::HTTP2::DualProtocolServer` built with its connection limit
    # and timeouts given in order. The limits live in `DualProtocolServer`
    # itself, so this class adds nothing; it keeps the constructor earlier
    # releases documented. Built without *timeouts* it applies
    # `ConnectionTimeouts.framework_default` (through 2.0.0-beta.18 it applied
    # none); pass `ConnectionTimeouts.new` for no deadlines.
    #
    # ```
    # server = Amber::Server::HTTPServerWithConnectionLimits.new(handler, Amber.settings.server.http2,
    #   Amber::Server::ConnectionLimit.new(3_000),
    #   Amber::Server::ConnectionTimeouts.new(keep_alive: 60.seconds, request_head: 10.seconds,
    #     request_body: 30.seconds, write: 30.seconds))
    # ```
    class HTTPServerWithConnectionLimits < Amber::HTTP2::DualProtocolServer
      def initialize(handler : HTTP::Handler, http2_settings : Amber::Configuration::HTTP2Config,
                     connection_limit : ConnectionLimit?, timeouts : ConnectionTimeouts = ConnectionTimeouts.framework_default,
                     reaper_interval : Time::Span = ConnectionReaper::DEFAULT_INTERVAL,
                     request_slot_pool : RequestSlotPool? = nil, buffer_bytesize : UInt32 = RequestSlotPool::DEFAULT_BUFFER_BYTESIZE)
        super(handler, http2_settings, request_slot_pool, buffer_bytesize,
          connection_limit: connection_limit, timeouts: timeouts, reaper_interval: reaper_interval)
      end
    end
  end
end
