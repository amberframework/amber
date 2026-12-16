require "socket"

module ClosedPortHelper
  # Fails the example while a listener still holds `127.0.0.1:port`.
  #
  # On Crystal 1.22.0 and later a connection attempt must be refused with
  # `Socket::ConnectError` and the text `Connection refused`. Before 1.22.0
  # that check cannot be made on macOS. Before 1.21.1,
  # `Crystal::EventLoop::Polling#connect` calls `connect(2)` a second time
  # once the socket becomes writable instead of reading `SO_ERROR`, and recent
  # macOS answers that second call with `EISCONN` for a refused connection, so
  # `TCPSocket.new` returns an unconnected socket whose `SO_ERROR` is
  # `ECONNREFUSED` (crystal-lang/crystal#17436, in 1.21.1). In 1.21.1 a late
  # refusal raises, but its message names a stale errno such as
  # `Operation now in progress` (crystal-lang/crystal#17619, in 1.22.0).
  # Before 1.22.0 a new listener binds `127.0.0.1:port` instead, and that
  # bind is refused while a socket listens on that exact address. It proves
  # less than the connection attempt: on macOS a listener on `0.0.0.0:port`
  # does not refuse it, because `TCPServer` sets `SO_REUSEADDR`.
  #
  # Port 0 fails the example: it names no listener.
  def expect_nothing_listening_on(port : UInt16) : Nil
    # Port 0 asks the system for any free port, so a bind to it proves nothing.
    fail "port 0 names no listener: give the port the listener was bound to" if port.zero?
    {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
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
