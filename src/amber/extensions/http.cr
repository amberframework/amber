module Amber
  module Extensions
    module HTTPServerContext
      property client_ip : Socket::IPAddress?
    end

    module HTTPServerResponse
      # Returns `true` once the status line and headers have gone to the
      # client, after which neither can change.
      def headers_sent? : Bool
        wrote_headers?
      end

      # Whether the server drops what is written to this response's body
      # and sends only its status line and headers. Amber's HTTP/1.1 request
      # loop (Crystal 1.22 and later) does this for HEAD requests and
      # responses with status 1xx, 204 or 304.
      def discards_its_body? : Bool
        false
      end
    end
  end
end
