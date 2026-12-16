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
  #
  # Port 0 fails the example: it names no listener.
  def expect_nothing_listening_on(port : UInt16) : Nil
    # Port 0 asks the system for any free port, so a bind to it proves nothing.
    fail "port 0 names no listener: give the port the listener was bound to" if port.zero?
    {% if compare_versions(Crystal::VERSION, "1.21.1") >= 0 %}
      connected = nil
      begin
        expect_raises(Socket::ConnectError, "Error connecting to '127.0.0.1:#{port}': Connection refused") do
          connected = TCPSocket.new("127.0.0.1", port.to_i32)
        end
      ensure
        connected.try &.close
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
