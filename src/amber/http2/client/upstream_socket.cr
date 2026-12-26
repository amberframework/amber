require "socket"

module Amber::HTTP2
  class Client
    # The TCP connection under every connection a `Client` opens, plaintext
    # or TLS. It is a `TCPSocket` that also tells its HTTP/1.1 session two
    # things stdlib keeps to itself:
    #
    # - `count_of_bytes_written`: the bytes the kernel accepted, summed from
    #   what each write(2) returned, below the socket's own write buffer. A
    #   request that failed on a reused connection with this count unchanged
    #   reached the server not at all, so even a POST may be sent again on a
    #   new connection (`HTTP1Session#send_request`).
    # - `count_of_buffered_bytes`: the bytes read from the kernel that sit in
    #   the read buffer unread, without filling the buffer (stdlib's
    #   `IO::Buffered#peek` fills an empty buffer, which on a healthy idle
    #   connection waits until the read timeout).
    #
    # `probe_receive_queue` adds a probe of the kernel's receive queue that
    # never waits: recv(2) of one byte with `MSG_PEEK | MSG_DONTWAIT`.
    class UpstreamSocket < TCPSocket
      # recv(2) flag: look at the bytes without taking them from the queue.
      MSG_PEEK = 0x2
      # recv(2) flag: return at once instead of waiting for a byte. Linux
      # numbers it 0x40; macOS and the BSDs number it 0x80.
      MSG_DONTWAIT = {% if flag?(:linux) %} 0x40 {% else %} 0x80 {% end %}

      @count_of_bytes_written = Atomic(Int64).new(0)

      # Connects to *host* on *port*, each address *host* resolves to for at
      # most *connect_timeout* when one is given.
      def initialize(host : String, port : Int32, connect_timeout : Time::Span? = nil)
        super(host, port, connect_timeout: connect_timeout)
      end

      # Connects to *host* on *port* for *dial*, trying each address *host*
      # resolves to in turn, each for at most *connect_timeout*, as
      # `TCPSocket.new` does. *dial* gets the socket before each connect, so
      # its last caller to leave can end a connect that waits; it raises here
      # once it has no caller left. The dial's fiber closes the socket then.
      def initialize(host : String, port : Int32, connect_timeout : Time::Span, dial : PendingDial)
        ::Socket::Addrinfo.tcp(host, port) do |address|
          super(address.family, address.type, address.protocol)
          dial.hold(self)
          connect(address, timeout: connect_timeout) do |error|
            dial.close_socket
            error
          end
        end
        dial.raise_if_unwanted
      end

      # Bytes the kernel has accepted on this socket so far.
      def count_of_bytes_written : Int64
        @count_of_bytes_written.get
      end

      # Bytes read from the kernel and still unread in the read buffer.
      def count_of_buffered_bytes : Int32
        @in_buffer_rem.size
      end

      # Probes the kernel's receive queue without waiting and returns what
      # it found: `ReceiveQueueState::Empty` for a healthy idle connection,
      # `PeerClosed` when the server has closed it, `HoldsBytes` when bytes
      # arrived that no request asked for, and `Failed` for any other error
      # (a reset, among others).
      def probe_receive_queue : ReceiveQueueState
        byte = uninitialized UInt8
        result = LibC.recv(fd, pointerof(byte).as(Void*), 1, MSG_PEEK | MSG_DONTWAIT)
        if result == 0
          ReceiveQueueState::PeerClosed
        elsif result > 0
          ReceiveQueueState::HoldsBytes
        elsif Errno.value.in?(Errno::EAGAIN, Errno::EWOULDBLOCK)
          ReceiveQueueState::Empty
        else
          ReceiveQueueState::Failed
        end
      end

      # Writes *slice* as `Socket#unbuffered_write` does, one write(2) at a
      # time, counting the bytes each one returned.
      #
      # It mirrors stdlib `src/socket.cr` `Socket#unbuffered_write` (line 580
      # in Crystal 1.22.3, 525 in 1.20.0) and reads `IO::Buffered`'s
      # `@in_buffer_rem`. Check both again on every toolchain move: a write
      # path that bypassed this method would count no bytes, and the client
      # could then send a POST again that the server already took. The
      # specs in `http1_session_hygiene_spec.cr` pin each write path.
      private def unbuffered_write(slice : Bytes) : Nil
        until slice.empty?
          count = @fd_lock.write { system_write(slice) }
          @count_of_bytes_written.add(count.to_i64)
          slice += count
        end
      end
    end

    # What `UpstreamSocket#probe_receive_queue` found.
    enum ReceiveQueueState
      Empty
      PeerClosed
      HoldsBytes
      Failed
    end
  end
end
