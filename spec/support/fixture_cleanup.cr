# Shutdown steps the TLS fixtures in `spec/fixtures/http2/` run when the
# peer may already be gone. Each rescues only the error its own operation
# raises in that case, so any other exception propagates and the first
# real failure of a handshake or drain stays visible.
module FixtureCleanup
  # Closes *io*. Closing a TLS socket sends close_notify and then closes
  # the TCP socket; when the peer has gone first, either step raises an
  # `IO::Error` (a `Socket::Error` among them), which is expected here.
  def self.close(io : IO) : Nil
    io.close
  rescue IO::Error
    # The peer closed first; nothing is left to release.
  end

  # Asks the fiber that receives on *channel* to stop. When that fiber
  # has already closed the channel, `Channel#send` raises
  # `Channel::ClosedError`, which is expected here.
  def self.signal_stop(channel : Channel(Nil)) : Nil
    channel.send(nil)
  rescue Channel::ClosedError
    # The fiber stopped on its own.
  end
end
