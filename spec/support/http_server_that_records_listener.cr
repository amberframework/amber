require "http/server"

# Keeps the last successfully bound listener available to the HTTP and TLS
# fixtures so both can query the same socket the server will accept on.
class HTTPServerThatRecordsListener < HTTP::Server
  # Returns the last bound listener, or nil before the first bind.
  getter listener : Socket::Server?

  # Records *socket* only after the server accepts it.
  def bind(socket : Socket::Server) : Nil
    super
    @listener = socket
  end
end
