module Amber
  class Server
    # The TCP socket under the IO a listener accepted: the IO itself for a
    # plaintext connection. `amber/tls` adds the overload that looks under a
    # Beryl TLS socket, so closing what this returns ends an HTTPS
    # connection's reads and writes without going through its TLS layer.
    module TCPSocketUnder
      def self.find(io : IO) : IO
        io
      end
    end
  end
end
