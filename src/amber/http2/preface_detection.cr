module Amber::HTTP2
  # Decides whether a new connection speaks HTTP/2.
  #
  # Over TLS the client's ALPN choice decides. On a plaintext listener (TCP
  # or a UNIX socket) the first bytes decide: a connection that opens with
  # the 24-byte HTTP/2 preface is prior-knowledge h2c, and any other is
  # HTTP/1.1. The bytes are looked at in the socket's read buffer without
  # being consumed whenever they are all there, so an HTTP/1.1 connection
  # reaches the stdlib processor untouched; only a first read that ends
  # inside a possible preface makes the detection read on, and then hands
  # the bytes it read to the protocol that won (`#list_of_early_bytes`).
  struct PrefaceDetection
    # The client connection preface (RFC 9113, section 3.4).
    PREFACE = Mica::HTTP2::PREFACE

    # The ALPN protocol id of HTTP/2 over TLS (RFC 9113, section 3.2).
    ALPN_PROTOCOL = "h2"

    getter? is_http2 : Bool

    # Bytes read from the socket that the chosen protocol must see first.
    getter list_of_early_bytes : Bytes

    def initialize(@is_http2 : Bool, @list_of_early_bytes : Bytes = Bytes.empty)
    end

    # Detects the protocol of *io*. *serves_h2c* allows prior-knowledge
    # HTTP/2 on a plaintext connection. A TLS handshake runs here; its
    # failure raises an `IO::Error`.
    def self.detect(io : IO, serves_h2c : Bool) : self
      if io.responds_to?(:alpn_protocol)
        # Peeking completes the handshake, turning its failures into
        # `IO::Error`s, before the negotiated protocol is read.
        io.peek
        return new(io.alpn_protocol == ALPN_PROTOCOL)
      end
      return new(false) unless serves_h2c

      detect_preface(io)
    end

    private def self.detect_preface(io : IO) : self
      buffered = io.peek
      return new(false) if buffered.nil? || buffered.empty?

      compared_bytesize = Math.min(buffered.size, PREFACE.size)
      return new(false) unless buffered[0, compared_bytesize] == PREFACE[0, compared_bytesize]
      return new(true) if compared_bytesize == PREFACE.size

      read_preface(io)
    end

    # Reads until the preface is complete or a byte differs, never past the
    # preface's length.
    private def self.read_preface(io : IO) : self
      early_bytes = Bytes.new(PREFACE.size)
      read_bytesize = 0
      while read_bytesize < PREFACE.size
        count = io.read(early_bytes[read_bytesize, PREFACE.size - read_bytesize])
        break if count == 0
        matches = early_bytes[read_bytesize, count] == PREFACE[read_bytesize, count]
        read_bytesize += count
        return new(false, early_bytes[0, read_bytesize]) unless matches
      end
      new(read_bytesize == PREFACE.size, early_bytes[0, read_bytesize])
    end
  end
end
