module Amber::HTTP2
  # How a server connection waits for its next bytes without a buffer of its
  # own. A TLS socket keeps the plaintext of the record it opened last, so
  # the connection can wait on it, then borrow a buffer from `BufferPool`
  # only to copy those bytes out. `amber/tls` adds overloads for TLS sockets.
  module PlaintextWait
    # Waits until *io* holds bytes to read and returns how many, 0 at the
    # end of the stream; nil when *io* cannot wait without a read buffer of
    # the caller's (the caller then reads into one).
    def self.wait_for_plaintext(io : IO) : Int32?
      nil
    end
  end
end
