require "socket"

module ClosedPortHelper
  # Fails the example unless nothing listens on `127.0.0.1:port` any more.
  #
  # On Crystal 1.21.1 and later a connection attempt must be refused with
  # `Socket::ConnectError`. Before 1.21.1 that check cannot be made on macOS:
  # `Crystal::EventLoop::Polling#connect` calls `connect(2)` a second time
  # once the socket becomes writable instead of reading `SO_ERROR`, and recent
  # macOS answers that second call with `EISCONN` for a refused connection, so
  # `TCPSocket.new` returns an unconnected socket whose `SO_ERROR` is
  # `ECONNREFUSED` (crystal-lang/crystal#17436, fixed in 1.21.1). There a new
  # listener binds the same address instead: the bind is refused while any
  # socket still listens on it.
  def expect_nothing_listening_on(port : UInt16) : Nil
    {% if compare_versions(Crystal::VERSION, "1.21.1") >= 0 %}
      expect_raises(Socket::ConnectError, "Error connecting to '127.0.0.1:#{port}': Connection refused") do
        TCPSocket.new("127.0.0.1", port.to_i32)
      end
    {% else %}
      begin
        TCPServer.new("127.0.0.1", port.to_i32).close
      rescue ex : Socket::BindError
        fail "a socket still listens on 127.0.0.1:#{port}: #{ex.message}"
      end
    {% end %}
  end
end
