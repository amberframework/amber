module Amber
  module WebSockets
    # Decides whether a WebSocket handshake may go on, from its `Origin`.
    #
    # A page on any site can open a WebSocket to the application, and the
    # visitor's browser sends the application's cookies with it. A socket
    # that authorizes by session would then serve the other site's script as
    # the visitor (cross-site WebSocket hijacking), and the handshake passes
    # by every pipe that could object. The browser does name the page's
    # origin, in `Origin`, so the handshake is held to it here: the
    # application's own origin, and the origins listed in
    # `Amber::Configuration::WebSocketsConfig`, may connect.
    #
    # :nodoc:
    struct HandshakeOrigin
      def initialize(@config : Amber::Configuration::WebSocketsConfig)
      end

      # Whether the handshake *request* comes from an origin that may open a
      # WebSocket. A request with no `Origin` is not from a browser; it is
      # accepted unless the application requires an origin.
      def allows?(request : HTTP::Request) : Bool
        origin = request.headers["Origin"]?
        return !@config.origin_required? if origin.nil?

        list_of_allowed_origins = @config.allowed_origins
        return true if list_of_allowed_origins.includes?(Amber::Configuration::WebSocketsConfig::ANY_ORIGIN)
        return true if list_of_allowed_origins.includes?(origin)

        own_origin?(origin, request)
      end

      # Whether *origin* is the origin the request itself was sent to: the
      # host and port of its `Host`, over a scheme at least as safe as the
      # request's. A page loaded over plain HTTP is not the origin of an
      # application reached over HTTPS, even on the same host.
      private def own_origin?(origin : String, request : HTTP::Request) : Bool
        scheme, separator, authority = origin.partition("://")
        return false unless separator == "://"
        return false unless scheme == "https" || scheme == "http"
        return false if scheme == "http" && request.https?

        host = request.headers["Host"]?
        return false if host.nil? || host.empty? || authority.empty?

        without_default_port(authority, scheme) == without_default_port(host.downcase, scheme)
      end

      private def without_default_port(authority : String, scheme : String) : String
        default_port = scheme == "https" ? ":443" : ":80"
        authority.rchop?(default_port) || authority
      end
    end
  end
end
