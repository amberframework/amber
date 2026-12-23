module Amber::HTTP2
  # Serves one HTTP/2 connection until the client leaves, an error ends it,
  # it goes idle, or the server drains it.
  #
  # The protocol state lives in one `Mica::HTTP2::Connection`, which does no
  # I/O. Around it run:
  #
  # - the reader (the fiber that calls `#perform`): reads the socket, feeds
  #   the core and acts on the events it returns. A request that arrived
  #   whole while no other stream is open it serves itself, as HTTP/1.1
  #   serves a request in the connection's fiber; every other request gets
  #   a handler fiber of its own (`Stream#serve`). When the stream it
  #   serves must wait (window, outbound room) or runs past
  #   `INLINE_SERVE_LIMIT`, reading goes on in a new reader fiber. A
  #   tunnel (an extended CONNECT: a WebSocket) alone on its connection is
  #   served by the reader too, and its handler reads the socket itself
  #   whenever its read of the tunnel would wait (see
  #   `#wait_for_request_data`), so a lone WebSocket costs one fiber, as
  #   on HTTP/1.1;
  # - the writer: one fiber at a time holds the right to write the socket
  #   (see `#write_outbound`) and writes every byte the core has queued,
  #   with one flush, so the frames of many streams leave together. A
  #   handler that queues frames writes them itself when nobody holds the
  #   right, so a stream the reader serves inline writes from the reader's
  #   fiber; the watchdog hands reading off to a new fiber once an inline
  #   serve runs past its limit, so a write that blocks there does not stop
  #   reading for long. The reader acting on frames (a PING, a SETTINGS
  #   change, a window update) and the watchdog never write: they start a
  #   writer fiber, which ends once nothing is queued. An idle connection
  #   has no writer fiber. A WebSocket message on a tunnel takes the right
  #   itself when nothing is queued and writes its frame straight from its
  #   own buffers (`#send_frame_directly`), giving the right up without the
  #   lock. It leaves send credit with the tunnel, on which the tunnel's
  #   next messages take the right without the lock too (`SocketWriteRight`,
  #   `#take_back_tunnel_send_credit`). A lone stream's response writes its
  #   HEADERS and DATA directly when they fit one frame and the windows, or
  #   its HEADERS alone when it has no body (`#send_response`). Any
  #   error while writing (not only an `IO::Error`) gives up the right to
  #   write and closes the connection;
  # - the process-wide `DeadlineWatchdog`: enforces the preface, idle,
  #   header and PING timeouts, moves a drain to its second GOAWAY, and
  #   shuts the socket down when a connection closed by force (a timeout,
  #   an abort, an error) has not closed within `CLOSE_GRACE_PERIOD` (a
  #   client that stopped reading). One fiber checks every connection.
  #
  # A connection that closes in good order (drained, or the client's
  # GOAWAY) sends every queued byte however slowly the client reads; the
  # socket's write timeout ends a client that takes nothing, and the drain
  # timeout a drain that takes too long. The writer then closes lingering:
  # it half-closes the socket and lets the reader take the client's last
  # bytes until the client closes, so the client reads every frame (some
  # may still sit in the kernel's send buffer) before it sees the close. A
  # client that has not closed within the write timeout is treated as one
  # that takes nothing; after a forced close the wait is `LINGER_PERIOD`.
  #
  # Every touch of the core, the stream table and the request bodies happens
  # under one lock per connection, except a tunnel's message sent on credit,
  # which touches none of them. Handler fibers take the lock only to queue
  # their frames or read their body, never across I/O, and wait outside it.
  #
  # Requests served inline share the connection's fiber, so fiber-local
  # state (the fiber's name, a `Log.context` set with `Log.context.set`)
  # carries from one request to the next on a connection, as it does on
  # HTTP/1.1 keep-alive; handlers scope log context with
  # `Log.with_context`.
  #
  # Flow control becomes backpressure: a handler whose stream or connection
  # window is spent, or whose frames would push the outbound queue past
  # `OUTBOUND_HIGH_WATER_BYTESIZE`, waits until the client opens the window
  # or the writer drains the queue.
  class ServeConnection
    include DeadlineWatchdog::WatchedConnection
    include InlineTunnelSweep::SweptConnection

    # Response bytes queued in the core, not yet taken by the writer, past
    # which handlers wait: it bounds the memory a client that reads slowly
    # can hold on the server.
    OUTBOUND_HIGH_WATER_BYTESIZE = 262_144

    # The longest head a direct send (`#send_frame_directly`) takes: a
    # WebSocket frame header with a 64-bit length and a masking key.
    DIRECT_SEND_MAX_HEAD_BYTESIZE = StreamTunnel::MOST_MESSAGE_HEAD_BYTESIZE

    # The most bytes a response's direct send (see `#send_response`) writes
    # before its payload: the response's HEADERS frame, when it goes out
    # with the payload, and the DATA frame's header. A response whose header
    # block is larger is queued instead.
    DIRECT_SEND_MAX_LEADING_BYTESIZE = 1_024

    # The opaque data of the PING that times the drain's round trip.
    DRAIN_PING_OPAQUE = "amberGOA".to_slice

    # The opaque data of the PING that checks a silent client is still there.
    LIVENESS_PING_OPAQUE = "amberLIV".to_slice

    # Request body bytes the server takes in and drops, after the response
    # is complete, before it asks the client to stop with RST_STREAM
    # NO_ERROR (RFC 9113 section 8.1).
    DISCARD_LIMIT_BYTESIZE = 1_048_576

    # The header block of a 100 (Continue) response.
    LIST_OF_CONTINUE_HEADERS = [::Mica::HPACK::Header.new(":status", "100")]

    # The shortest pause of the watchdog between two checks.
    SHORTEST_WATCHDOG_PAUSE = 50.milliseconds

    # How long the reader may serve one stream itself before a new fiber
    # takes over reading (see `#receive`), unless the connection is made
    # with another `inline_serve_limit`; it is also how often the watchdog
    # looks while the reader serves streams. The handler of an inline tunnel
    # that goes back to its work after a read of its own is timed by
    # `InlineTunnelSweep`, which hands reading off between this limit and
    # the limit plus `InlineTunnelSweep::INTERVAL`.
    INLINE_SERVE_LIMIT = SHORTEST_WATCHDOG_PAUSE

    # How long a connection closed by force may take to send its last
    # frames before the watchdog shuts the socket down, which ends a write
    # blocked on a client that stopped reading.
    CLOSE_GRACE_PERIOD = 1.second

    # How long the writer of a connection closed by force waits, after
    # half-closing the socket, for the client to close its side before it
    # closes the socket itself. A connection closed in good order waits up
    # to the write timeout instead, since the client may still be reading
    # the last frames out of the kernel's send buffer.
    LINGER_PERIOD = 1.second

    getter remote_address : Socket::Address?
    getter local_address : Socket::Address?
    # The TCP connection under the socket (`Amber::Server::TCPSocketUnder`),
    # whose state tells each stream's handler whether the client is still
    # there (`Amber::Server::PeerPresence`).
    getter tcp_socket : IO

    # Where the streams of this connection take their responses with
    # request slots off.
    getter response_pool : ResponsePool
    # The slot pool every stream's fresh output takes its buffer from, or
    # `nil` with request slots off.
    getter request_slot_pool : Amber::Server::RequestSlotPool?
    # The right to write the socket (see `#write_outbound`), shared with the
    # connection's tunnels: the lone tunnel takes it without the lock on send
    # credit, every other fiber under the lock. A direct sender gives it up
    # without the lock.
    protected getter write_right : SocketWriteRight
    # The limits and timeouts this connection runs under.
    getter policy : ConnectionPolicy

    @lock = Mutex.new
    @request_slot_source : Amber::Server::RequestSlotSource? = nil
    @streams = {} of Int32 => Stream
    # The responses of streams whose handler has taken one and not yet
    # given it back; their leases are released when the connection ends.
    @list_of_responses_in_flight = Set(StreamResponse).new
    @list_of_new_streams = [] of Stream
    # Bytes dropped so far on each stream whose handler finished before its
    # request body did.
    @discarded_bytesize_by_stream_id = {} of Int32 => Int64
    @list_of_streams_waiting_for_window = Set(Stream).new
    @list_of_streams_waiting_for_queue = Set(Stream).new
    @queued_bytesize = 0
    # The writer's copy of what the core queued, borrowed from `BufferPool`
    # while the writer holds the right to write; empty otherwise.
    @outbound_copy = Bytes.empty
    # Signaled once the teardown (see `#tear_down`) is done.
    @writer_stopped = Channel(Nil).new(1)
    @reader_stopped = Channel(Nil).new(1)
    @highest_stream_id = 0
    @has_received_settings = false
    @incomplete_input_since : Time::Instant? = nil
    @liveness_ping_sent_at : Time::Instant? = nil
    @is_draining = false
    # Set when the server starts a drain, which open tunnels are told of.
    @has_told_tunnels_of_drain = false
    @has_sent_final_goaway = false
    @drain_started_at : Time::Instant? = nil
    @is_closing = false
    # Set when the connection is closed by force (see `#begin_closing`).
    @forced_close_started_at : Time::Instant? = nil
    @has_shut_down_socket = false
    @is_over = false
    # Where a direct send builds what it writes before its payload, to write
    # it as one slice: the DATA frame's header and the WebSocket frame's
    # header (`#send_frame_directly`), or a response's HEADERS frame and the
    # DATA frame's header (`#send_response`). Used only by the fiber that
    # holds the right to write; empty until the connection's first direct
    # send, and grown to the largest head sent, at most
    # `DIRECT_SEND_MAX_LEADING_BYTESIZE`.
    @direct_send_head = Bytes.empty
    # Set once a writer took the last right to write of a closing
    # connection, to close its socket (see `#tear_down`).
    @has_begun_teardown = false
    # The stream the reader is serving itself (see `#serve_inline`), and
    # when it began; nil while the reader reads.
    @stream_served_inline : Stream? = nil
    @inline_serve_started_at : Time::Instant? = nil
    # Counts the reader's inline serves, so the watchdog can tell a busy
    # connection (it checks every `INLINE_SERVE_LIMIT`) from an idle one.
    @inline_serve_count = 0_u64
    @inline_serve_count_seen_by_watchdog = 0_u64
    # When the watchdog will next run, so a reader that starts an inline
    # serve wakes it only when that is too late.
    @watchdog_due_at : Time::Instant? = nil
    # Which reader fiber holds the right to read the socket: each hand-off
    # (`#hand_off_reading`) starts a new reader with the next number.
    @reader_generation = 0
    # IO dispatch can reach both the reader and the tunnel's receive path
    # from logging alone. Both paths serve a stream through this proc, bound
    # to `#serve_stream` when the connection is built (it reads `@handler`,
    # which `initialize` sets once), so neither path compiles every handler
    # for a log-only caller (#1613).
    @serve_stream : Proc(Stream, Nil)
    # Signaled when the last reader stops, for `#perform`, whose own reader
    # may have handed reading off.
    @reading_ended = Channel(Nil).new(1)
    # The tunnel the reader serves itself (see `#take_stream_to_serve_inline`)
    # until its handler returns, whether or not it holds the right to read
    # at the moment; nil otherwise.
    @inline_tunnel : Stream? = nil
    # Set while the inline tunnel's handler reads the socket.
    @is_tunnel_reading_socket = false
    # Set while `InlineTunnelSweep` lists this connection as one whose
    # inline tunnel's handler is at work (see `#start_inline_tunnel_clock`).
    @is_listed_in_inline_tunnel_sweep = false
    # Set while the inline tunnel's handler, having handed reading off,
    # waits for bytes of its tunnel: the reader then hands reading back.
    @is_inline_tunnel_waiting = false
    # Set once a read of the inline tunnel's handler saw the socket end.
    @has_read_to_end = false
    # One buffer per connection, for a socket that cannot be waited on
    # without one (h2c; see `#read_socket`), kept across reads: a reader
    # that handed reading off never reads again, so its successor reads
    # into the same one, unless a view still points into it
    # (`#keep_inline_tunnel_view_valid` then replaces it). Replaced under
    # the lock; read by the fiber that holds the right to read.
    @read_buffer = ReadBuffer.new
    # The borrowed buffer of the last read while request bodies still view
    # payloads Mica lent from it; it goes back to `BufferPool` once they
    # copied what they had not read (`#keep_lent_request_bytes`). Changed
    # under the lock.
    @lent_read_buffer : Bytes? = nil
    # The request bodies that hold DATA payloads Mica lent from the last
    # read (see `RequestBody#append`), copied before the next socket read
    # (`#keep_lent_request_bytes`). Changed under the lock, and only by the
    # fiber that holds the right to read, so that fiber may see it empty
    # without the lock (`#keep_lent_bytes_before_read`).
    @list_of_bodies_holding_lent_bytes = [] of RequestBody
    # Called once the connection is over (see `#when_over`).
    @when_over : Proc(Nil)? = nil
    # With request slots off: the output, with its buffer, of the last
    # request that finished cleanly (its response closed, its lease released
    # with no write in flight), kept for the connection's next request so
    # that request skips the server pool's lock (see `#take_response`); nil
    # while a stream uses it, once the connection is over, and always with
    # request slots on. The request that takes it binds its lease under a
    # new generation and gets its own `StreamResponse` and `OutputHandle`;
    # no handler sees this output.
    @spare_output : StreamResponse::PooledStreamOutput? = nil

    # collar: none, a connection is driven only over a live socket; the HTTP/2 fuzz and server specs drive it (request_slot_http2_fuzz_spec.cr, dual_protocol_server_spec.cr)
    def initialize(@socket : IO, @handler : ::HTTP::Handler, @policy : ConnectionPolicy,
                   @response_pool : ResponsePool = ResponsePool.new, @list_of_early_bytes : Bytes = Bytes.empty,
                   @inline_serve_limit : Time::Span = INLINE_SERVE_LIMIT,
                   @request_slot_pool : Amber::Server::RequestSlotPool? = nil)
      @core = ::Mica::HTTP2::Connection.new(:server, @policy.limits)
      @write_right = SocketWriteRight.new(@socket)
      if pool = @request_slot_pool
        @request_slot_source = Amber::Server::RequestSlotSource.new(pool, pool.buffer_bytesize)
      end
      @started_at = Time.instant
      @last_received_at = @started_at
      @remote_address = self.class.remote_address_of(@socket)
      @local_address = self.class.local_address_of(@socket)
      @tcp_socket = Amber::Server::TCPSocketUnder.find(@socket)
      # A write blocked this long on a client that takes no bytes fails, so
      # no fiber waits on such a client forever.
      socket = @socket
      socket.write_timeout = @policy.write_timeout if socket.responds_to?(:write_timeout=)
      # The reader's `ReadBuffer` is the connection's only read buffer: a
      # buffered socket (plaintext h2c on an h2-only listener) reads straight
      # into it instead of making its own 32 KiB buffer and copying out of it
      # for every read under 16 KiB. On a port shared with HTTP/1.1 the
      # preface check's `peek` has already made that buffer; turning
      # buffering off stops the copies but does not free it. Bytes it already
      # buffered are still read first.
      socket.read_buffering = false if socket.is_a?(IO::Buffered)
      @serve_stream = ->serve_stream(Stream)
    end

    # Returns the peer address of *socket*, or nil when it has none (or lost
    # it: a peer that already reset the connection).
    def self.remote_address_of(socket : IO) : Socket::Address?
      socket.remote_address if socket.responds_to?(:remote_address)
    rescue error : Socket::Error
      Log.debug { "HTTP/2 connection has no peer address: #{error.message}" }
      nil
    end

    # Returns the local address of *socket*, or nil when it has none.
    def self.local_address_of(socket : IO) : Socket::Address?
      socket.local_address if socket.responds_to?(:local_address)
    rescue error : Socket::Error
      Log.debug { "HTTP/2 connection has no local address: #{error.message}" }
      nil
    end

    # Serves the connection; returns once it is closed.
    # collar: none, driven only over a live socket by the HTTP/2 fuzz and server specs (request_slot_http2_fuzz_spec.cr, dual_protocol_server_spec.cr)
    def perform : Nil
      @lock.synchronize do
        wake_watchdog
        # The server preface (SETTINGS) is queued.
        start_writer
      end
      # This fiber's reader may hand reading off to another fiber; the
      # connection is over only once the last reader stops.
      @reading_ended.receive unless run_reader(0)
    ensure
      shut_down
      release_unfinished_responses
    end

    # Starts a graceful drain (RFC 9113 section 6.8): GOAWAY with the largest
    # stream id and a PING, then, once the PING returns, GOAWAY with the last
    # stream the server accepted. Open streams finish; the connection closes
    # when the last one does. A connection that is already closing, or
    # whose core has ended, has nothing to drain.
    # collar: none, needs a live connection; the drain cases of tunnel_send_credit_spec.cr and websocket_over_http2_spec.cr drive it
    def start_drain : Nil
      list_of_tunnels = [] of StreamTunnel
      @lock.synchronize do
        return if @is_draining || @is_over || @is_closing || @core.closed?
        take_back_tunnel_send_credit
        @is_draining = true
        @has_told_tunnels_of_drain = true
        @drain_started_at = Time.instant
        @streams.each_value do |stream|
          if tunnel = stream.tunnel
            list_of_tunnels << tunnel
          end
        end
        begin
          @core.close
          @core.ping(DRAIN_PING_OPAQUE)
        rescue error : ::Mica::HTTP2::ConnectionStateError
          abort_streams
          begin_closing("drain refused by the core: #{error.message}", is_forced: true)
        end
        close_when_idle
        wake_watchdog
      end
      wake_writer
      # A WebSocket ends its stream at once (close 1001) rather than at the
      # drain timeout.
      list_of_tunnels.each(&.notify_drain)
    end

    # Records *tunnel* as *stream*'s, gives the stream its writer's own
    # wakeup, and tells the tunnel of the drain at once when the server
    # started one before the tunnel opened.
    protected def register_tunnel(stream : Stream, tunnel : StreamTunnel) : Nil
      has_drain_started = @lock.synchronize do
        stream.open_send_wakeup
        stream.tunnel = tunnel
        @has_told_tunnels_of_drain
      end
      tunnel.notify_drain if has_drain_started
    end

    # Ends the connection now: open streams are reset and the socket closes
    # after a final GOAWAY, or after `CLOSE_GRACE_PERIOD` when the client
    # takes no more bytes.
    def abort : Nil
      @lock.synchronize do
        return if @is_over
        abort_streams_with_goaway
      end
      wake_writer
    end

    # Returns `true` once the connection has stopped serving.
    def over? : Bool
      @lock.synchronize { @is_over }
    end

    # Queues *slice* as DATA on *stream* (with END_STREAM when *ends_stream*),
    # sending the stream's staged headers first. Waits while flow control or
    # the outbound queue holds the bytes back. Raises `StreamClosedError`
    # when the stream was reset or the connection closed.
    #
    # With *stall_timeout*, a wait in which no byte can leave lasts at most
    # that long; then the stream is reset with CANCEL and `StreamClosedError`
    # is raised. A tunnel (a WebSocket, say) passes the write timeout: its
    # writer is often another stream's fiber (a broadcast), which a client
    # that never opens the stream window would otherwise hold forever.
    #
    # A lone stream whose bytes fit one DATA frame and the send windows, on
    # a connection with nothing queued and no writer, sends them directly:
    # under the same take of the lock it takes the right to write, copies
    # its HEADERS frame (when it sends them now) out of the core and takes
    # the DATA frame's header from the core
    # (`Mica::HTTP2::Connection#take_data_frame_header_for_direct_send`);
    # outside the lock it writes those, then *slice* from the caller's
    # buffer, and gives the right up as `#send_frame_directly` does. The
    # payload is copied only by the socket, as on HTTP/1.1. A pass with no
    # payload (a body-less response's HEADERS with END_STREAM, or
    # END_STREAM alone) writes the frames it queued the same way, without
    # waking or becoming the queued writer.
    # collar: none, internal to a live connection; its waits, resets and finishes are driven by request_slot_http2_fuzz_spec.cr, its direct sends by response_direct_send_spec.cr
    protected def send_response(stream : Stream, slice : Bytes, ends_stream : Bool, stall_timeout : Time::Span? = nil) : Nil
      remaining = slice
      stalls_until : Time::Instant? = nil
      loop do
        sent_bytesize = 0
        must_wait = false
        writes_inline = false
        # What a direct send writes before its payload; empty when this
        # pass does not hold the right to write.
        direct_head = Bytes.empty
        sends_payload_directly = false
        @lock.synchronize do
          take_back_tunnel_send_credit
          check_stream_open(stream)
          # Bytes for a response another call already ended (a fiber the
          # handler started, still writing after the handler returned) go
          # nowhere; the writer learns it.
          if stream.has_ended_response? && !remaining.empty?
            raise StreamClosedError.new("HTTP/2 stream #{stream.id} has already ended its response")
          end
          # A lone stream writes its own frames: no other stream's frames
          # would join them, so waking the writer would only add a hop.
          writes_inline = @streams.size <= 1
          # Checked before the headers are queued: the core's queue must
          # hold nothing of another sender's.
          can_send_directly = writes_inline && can_send_response_directly?(stream, remaining)
          unless stream.has_sent_headers?
            headers_end_stream = ends_stream && remaining.empty?
            @core.send_headers(stream.id, stream.take_staged_headers, headers_end_stream)
            stream.mark_response_ended if headers_end_stream
          end
          if can_send_directly && !remaining.empty?
            direct_head, sends_payload_directly = take_direct_response_head(stream, remaining.size, ends_stream)
          end
          if !direct_head.empty?
            # This fiber holds the right to write: nothing here may raise
            # before `#write_directly` gives it up. Headers that went out
            # alone leave the payload to the next pass.
            if sends_payload_directly
              sent_bytesize = remaining.size
              stream.mark_response_ended if ends_stream
            end
          elsif stream.has_ended_response?
            # Done: the headers carried END_STREAM.
          elsif remaining.empty?
            if ends_stream
              @core.end_stream(stream.id)
              stream.mark_response_ended
            end
          elsif @queued_bytesize >= OUTBOUND_HIGH_WATER_BYTESIZE
            must_wait = true
            @list_of_streams_waiting_for_queue << stream
          else
            sent_bytesize = @core.send_data(stream.id, remaining, ends_stream)
            @queued_bytesize += sent_bytesize
            if sent_bytesize < remaining.size
              must_wait = true
              # The core queues less when the window is spent, or when its
              # outbound queue is full; each has its own wakeup.
              if @core.local_flow_control_window(stream.id) > 0
                @list_of_streams_waiting_for_queue << stream
              else
                @list_of_streams_waiting_for_window << stream
              end
            elsif ends_stream
              stream.mark_response_ended
            end
          end
          # A pass with no payload queued only frames of its own (a body-less
          # response's HEADERS with END_STREAM, or END_STREAM alone): they
          # go out directly too. Nothing below may raise once the right is
          # taken.
          direct_head = take_direct_frames_head if can_send_directly && remaining.empty?
          # The core can queue a frame in this very take, after the copy-out:
          # the END_STREAM that closes the stream
          # (`Mica::HTTP2::Connection#close_stream`) keeps its unread
          # request bytes for an acknowledgment, and past
          # `CLOSED_STREAMS_KEPT` (1,024) such streams it credits the
          # oldest one's bytes back (`credit_connection`), which queues a
          # connection WINDOW_UPDATE once half a window is pending. Until
          # the handler finishes, its credit can still be evicted. The
          # direct sender writes it as it gives the right up, so a client
          # waiting on the connection window is not held until this
          # stream's handler returns.
          @write_right.ask_for_writer if !direct_head.empty? && @core.outbound_bytes > 0
          # A stream the reader serves itself waits on what only a reader
          # brings in (WINDOW_UPDATE) or takes out (the writer's drain).
          hand_off_reading(stream) if must_wait
        end
        if !direct_head.empty?
          write_directly(direct_head, remaining[0, sent_bytesize])
          remaining += sent_bytesize
          return if remaining.empty?
          next
        elsif writes_inline
          write_outbound
        else
          wake_writer
        end
        remaining += sent_bytesize
        return unless must_wait
        if stall_timeout
          # The clock restarts only when bytes leave, so wakeups that bring
          # no window (a connection WINDOW_UPDATE, say) do not extend it.
          now = Time.instant
          deadline = stalls_until
          deadline = now + stall_timeout if deadline.nil? || sent_bytesize > 0
          stalls_until = deadline
          time_left = deadline - now
          next if time_left.positive? && stream.wait_for_send_wakeup(time_left)
          reset_stream(stream, ::Mica::HTTP2::ErrorCode::Cancel)
          raise StreamClosedError.new("HTTP/2 stream #{stream.id} took no bytes for #{stall_timeout}")
        end
        stream.wait_for_send_wakeup
      end
    rescue error : ::Mica::HTTP2::ConnectionStateError
      raise StreamClosedError.new(error.message)
    end

    # Writes *head* and *payload* (a WebSocket frame's header and payload)
    # to the socket as one DATA frame on *stream*, straight from the
    # caller's slices, and returns `true`; returns `false`, having sent
    # nothing, when the frame cannot go out at once, and the caller sends
    # the bytes with `#send_response` instead.
    #
    # It goes out at once when, under one take of the lock, the connection
    # is not closing, *stream* is its only stream (the queued path's own
    # rule for writing in the sender's fiber, so a sender that serves many
    # connections, a broadcast, never waits on the socket of a connection
    # it shares with other streams), the stream has sent its headers and not
    # ended its response, no fiber holds the right to write, and the core takes the
    # frame (`Mica::HTTP2::Connection#take_data_frame_header_for_direct_send`:
    # the frame fits the peer's frame size and both send windows, and no
    # frame waits in the core's queue, so the bytes keep their order). The
    # caller then holds the right to write: outside the lock it writes the
    # 9-byte DATA header and *head* as one slice (built in
    # `@direct_send_head`), then *payload*, and flushes once (on TLS, one
    # record and one socket write). The payload is copied only by the
    # socket (Beryl: into its pending plaintext, then while sealing).
    #
    # The same take of the lock leaves send credit with the tunnel, unless
    # the connection is draining, so its next messages need no lock
    # (`StreamTunnel#write_message`) until the credit is spent or taken back
    # (`#take_back_tunnel_send_credit`). Nothing else lends credit, so the
    # conditions above hold whenever some is lent.
    #
    # A write that fails gives up the right to write and closes the
    # connection, as on the queued path, and raises to the caller. Raises
    # `StreamClosedError` when the stream was reset or the connection
    # closed.
    # collar: none, a direct send needs a live connection; websocket_over_http2_spec.cr and direct_send_race_spec.cr drive it
    protected def send_frame_directly(stream : Stream, head : Bytes, payload : Bytes) : Bool
      return false if head.size > DIRECT_SEND_MAX_HEAD_BYTESIZE
      # The DATA frame's payload: the WebSocket frame's header and payload.
      data_bytesize = head.size.to_i64 + payload.size
      return false if data_bytesize > Int32::MAX
      frame_head = Bytes.empty
      @lock.synchronize do
        take_back_tunnel_send_credit
        check_stream_open(stream)
        # A tunnel message that skipped the tunnel's write lock waits for
        # the bytes a buffered send is handing over (see `StreamTunnel#write_message`).
        return false if stream.tunnel.try(&.sends_buffered_bytes?)
        return false if @is_closing || @has_begun_teardown || @write_right.held? || @streams.size > 1
        return false if stream.has_ended_response? || !stream.has_sent_headers?
        frame_head = direct_send_head(::Mica::HTTP2::FRAME_HEADER_SIZE + head.size)
        return false unless @core.take_data_frame_header_for_direct_send(stream.id, data_bytesize.to_i32, frame_head)
        @write_right.take_for_direct_send
        lend_tunnel_send_credit(stream) unless @is_draining
      end
      (frame_head + ::Mica::HTTP2::FRAME_HEADER_SIZE).copy_from(head)
      write_directly(frame_head[0, ::Mica::HTTP2::FRAME_HEADER_SIZE + head.size], payload)
      true
    rescue error : ::Mica::HTTP2::ConnectionStateError
      raise StreamClosedError.new(error.message)
    end

    # Reserves send window in the core and lends it to *stream*'s tunnel.
    # Runs under the lock, once the core gave *stream* a frame header for a
    # direct send: its HEADERS were sent and no frame waits before its next.
    # collar: none, needs a live connection; tunnel_send_credit_spec.cr drives it
    private def lend_tunnel_send_credit(stream : Stream) : Nil
      credit = @core.reserve_send_credit(stream.id, SocketWriteRight::MOST_CREDIT_BYTESIZE)
      @write_right.lend_credit(stream.id, credit.to_u16) if credit > 0
    end

    # Takes back the send credit lent to the tunnel and returns what it did
    # not use to the core, whose windows are then exact. A message the
    # tunnel is sending on credit at this moment goes out whole, before any
    # frame queued from now on; the next one takes the lock. Runs under the
    # lock, before (or in the same hold of the lock as) whatever depends on
    # the windows, on the stream being alone or open, or on the right to
    # write being taken only under the lock:
    #
    # - the core handling what the client sent, other than one plain DATA
    #   frame for the tunnel (`#receive`): another stream, a SETTINGS
    #   change, whose acknowledgment is queued in that hold of the lock, a
    #   WINDOW_UPDATE, RST_STREAM, GOAWAY;
    # - a send through the core, on any stream (`#send_response`,
    #   `#send_frame_directly`), END_STREAM included;
    # - the end of a stream (`#forget_stream`), a drain (`#start_drain`), a
    #   close (`#begin_closing`) and a failed write (`#give_up_writing`).
    # collar: none, needs a live connection; tunnel_send_credit_spec.cr drives every caller
    private def take_back_tunnel_send_credit : Nil
      return_send_credit_to_core(*@write_right.take_back_credit)
    end

    private def return_send_credit_to_core(stream_id : Int32, unused_bytesize : UInt16) : Nil
      @core.return_send_credit(stream_id, unused_bytesize.to_i32) if unused_bytesize > 0
    end

    # Returns whether the next pass of *stream*'s response, with *payload*,
    # can go to the socket directly (see `#send_response`): the response
    # has not ended, the connection is not closing or draining, no fiber
    # holds the right to write, nothing is queued in the core, and a
    # payload, when there is one, fits one DATA frame and both send
    # windows, so the core will take its frame header. Several streams,
    # queued control frames, a spent window or a drain send it through the
    # queue. The caller checks the stream is the connection's only one.
    # Runs under the lock, before the stream's headers are queued.
    # collar: none, needs a live connection; response_direct_send_spec.cr drives it
    private def can_send_response_directly?(stream : Stream, payload : Bytes) : Bool
      return false if stream.has_ended_response?
      return false if @is_closing || @is_draining || @has_begun_teardown || @write_right.held?
      # Frames another fiber queued can wait here, with no fiber holding the
      # right to write, when the connection's fibers run on a parallel
      # execution context: the reader (for example a PING acknowledgment or
      # an RST_STREAM), `#finish_stream`, `#reset_stream` and
      # `#read_request_body` (for example a WINDOW_UPDATE) queue under the
      # lock and wake the writer after releasing it. A copy-out would keep
      # their order, but the direct head holds only this pass's own frames,
      # so the queue's accounting (`@queued_bytesize`, the streams waiting
      # for the queue) stays the writer's.
      return false if @core.outbound_bytes > 0
      return true if payload.empty?
      payload.size <= @core.peer_max_frame_size && payload.size <= @core.local_flow_control_window(stream.id)
    end

    # Takes the right to write for a direct send of *payload_bytesize*
    # bytes on *stream* (see `#send_response`), and returns what to write
    # before the payload, with `true` when the payload goes out directly.
    # The core's queue holds only *stream*'s HEADERS frame, when it sent
    # them just now (`#can_send_response_directly?` held before they were
    # queued); it is copied out, so the core's queue is empty and the core
    # gives the DATA frame's header, written after it.
    #
    # Returns an empty slice, having changed nothing, when the queued
    # header block is too large for
    # `DIRECT_SEND_MAX_LEADING_BYTESIZE`: the caller queues the payload
    # behind it. Should the core refuse the frame header
    # (`#can_send_response_directly?` rules that out), headers already
    # copied out are returned alone, with `false`: the caller holds the
    # right to write, writes them, and sends the payload in a later pass;
    # with no headers copied out, the slice is empty and the right is not
    # taken. Runs under the lock.
    # collar: none, needs a live connection; response_direct_send_spec.cr drives it
    private def take_direct_response_head(stream : Stream, payload_bytesize : Int32, ends_stream : Bool) : {Bytes, Bool}
      queued_bytesize = @core.outbound_bytes
      head = take_queued_frames_into_direct_send_head(::Mica::HTTP2::FRAME_HEADER_SIZE)
      return {Bytes.empty, false} if head.empty?
      frame_head = head + queued_bytesize
      sends_payload = @core.take_data_frame_header_for_direct_send(stream.id, payload_bytesize, frame_head, ends_stream)
      head_bytesize = sends_payload ? queued_bytesize + ::Mica::HTTP2::FRAME_HEADER_SIZE : queued_bytesize
      @write_right.take_for_direct_send if head_bytesize > 0
      {head[0, head_bytesize], sends_payload}
    end

    # Takes the right to write for a direct send of the frames a response's
    # pass with no payload queued (see `#send_response`), and returns them;
    # returns an empty slice, having changed nothing, when nothing is queued
    # or the frames are past `DIRECT_SEND_MAX_LEADING_BYTESIZE` (the
    # writer then sends them). `#can_send_response_directly?` held before
    # the pass queued them, so they are all the pass's own. Runs under the
    # lock.
    # collar: none, needs a live connection; response_direct_send_spec.cr drives it
    private def take_direct_frames_head : Bytes
      return Bytes.empty if @core.outbound_bytes == 0
      head = take_queued_frames_into_direct_send_head(0)
      @write_right.take_for_direct_send unless head.empty?
      head
    end

    # Copies every frame queued in the core into the direct send head,
    # leaving *trailing_bytesize* bytes after them for the caller, and
    # returns that much of the head; returns an empty slice, copying
    # nothing, when it would be past `DIRECT_SEND_MAX_LEADING_BYTESIZE`.
    # Runs under the lock.
    private def take_queued_frames_into_direct_send_head(trailing_bytesize : Int32) : Bytes
      queued_bytesize = @core.outbound_bytes
      head = direct_send_head(queued_bytesize + trailing_bytesize)
      return head if head.empty?
      @core.data_to_send { |queued| head.copy_from(queued) }
      head[0, queued_bytesize + trailing_bytesize]
    end

    # Writes *head*, then *payload*, and flushes once, holding the right to
    # write a direct sender took; then gives the right up. A write that
    # fails gives up the right to write and closes the connection, as on the
    # queued path, and raises to the caller.
    # collar: none, needs a live connection; direct_send_race_spec.cr drives it
    private def write_directly(head : Bytes, payload : Bytes) : Nil
      begin
        @write_right.write(head, payload)
      rescue error
        close_after_failed_write(error)
        raise error
      end
      write_outbound if @write_right.give_up
    end

    # Gives up the right to write after a direct sender's write failed with
    # *error*, and closes the connection.
    # collar: none, needs a live connection; the failed write cases of direct_send_race_spec.cr and tunnel_send_credit_spec.cr drive it
    protected def close_after_failed_write(error : Exception) : Nil
      tear_down_in_writer_fiber if give_up_writing(error)
    end

    # Returns the buffer a direct send builds its head in, at least
    # *bytesize* bytes, or an empty slice when *bytesize* is past
    # `DIRECT_SEND_MAX_LEADING_BYTESIZE`. Made at the connection's first
    # direct send and grown to the next power of two a larger head needs.
    # Runs under the lock.
    private def direct_send_head(bytesize : Int32) : Bytes
      return Bytes.empty if bytesize > DIRECT_SEND_MAX_LEADING_BYTESIZE
      head = @direct_send_head
      return head if head.size >= bytesize
      @direct_send_head = Bytes.new(Math.pw2ceil(Math.max(bytesize, ::Mica::HTTP2::FRAME_HEADER_SIZE + DIRECT_SEND_MAX_HEAD_BYTESIZE)))
    end

    # Returns the response *stream*'s handler writes: around a fresh slot
    # output with request slots on; otherwise around the connection's spare
    # output when it holds one, or else around one from the server's pool.
    protected def take_response(stream : Stream) : StreamResponse
      response = new_response(stream)
      @lock.synchronize { @list_of_responses_in_flight << response }
      response
    end

    # Retires the response of a finished stream, releasing its lease and
    # closing its handle for good, so a reference a handler kept raises on
    # write and reaches no later request. With request slots off, when
    # *keeps_output* and no write of the request was in flight at the
    # release, the connection keeps the output as its spare; the server's
    # pool takes it when the connection already holds one or is over. An
    # output with a write still in flight (quarantined) is left to the
    # collector. Returns `true` when no write of the request was in flight
    # at the release; a response already retired repeats nothing and
    # returns `true`. A finished stream goes through `#finish_stream`,
    # which retires its response the same way under its one hold of the
    # lock; this form is the one the spare and reuse specs drive directly.
    # collar: none, internal to a live connection; every path is driven by request_slot_http2_fuzz_spec.cr and response_reuse_spec.cr
    protected def give_back_response(response : StreamResponse, keeps_output : Bool = true) : Bool
      retire_response(response) do |output|
        keep_spare_output(output) if keeps_output
      end
    end

    # Retires the response of a stream that becomes a tunnel, as
    # `#give_back_response` does, and gives its output, released with no
    # write in flight, back to the server's pool instead of keeping it as the
    # connection's spare. A tunnel can run for hours and never writes a
    # response, so the connection would otherwise hold a response buffer
    # (32 KiB with the default `server.request_slots.buffer_bytesize`) it
    # never uses; HTTP/1.1 likewise lets go of its buffer before the upgrade
    # handler runs (`Amber::Server::RequestLoop`). A stream that opens later
    # takes an output from the pool, as any connection's first stream does.
    # collar: none, called only by Stream#hand_off_to_tunnel; the tunnel hand-off case of response_reuse_spec.cr and websocket_over_http2_spec.cr drive it
    protected def give_back_response_before_tunnel(response : StreamResponse) : Bool
      retire_response(response) do |output|
        @response_pool.give_back_output(output)
      end
    end

    # Retires *response* once, forgetting it as in flight, and yields its
    # output when it is a pooled one released with no write in flight.
    # Returns whether no write was in flight; `true` for a response already
    # retired.
    # collar: none, called only by #give_back_response and #give_back_response_before_tunnel, whose specs drive it
    private def retire_response(response : StreamResponse, & : StreamResponse::PooledStreamOutput ->) : Bool
      @lock.synchronize { @list_of_responses_in_flight.delete(response) }
      retired = response.retire
      return true unless retired
      output, released_cleanly = retired
      yield output if released_cleanly && output.is_a?(StreamResponse::PooledStreamOutput)
      released_cleanly
    end

    # Keeps *output*, released cleanly, as the connection's spare, or gives
    # it to the server's pool when the connection already holds one or is
    # over.
    # collar: none, called only by #give_back_response (#finish_stream uses #keeps_as_spare_output? under its own hold of the lock); the spare cases of response_reuse_spec.cr and spare_output_safety_spec.cr drive it
    private def keep_spare_output(output : StreamResponse::PooledStreamOutput) : Nil
      is_kept = @lock.synchronize { keeps_as_spare_output?(output) }
      @response_pool.give_back_output(output) unless is_kept
    end

    # Takes *output* as the connection's spare when it holds none and is
    # not over; returns whether it did. Runs under the lock.
    private def keeps_as_spare_output?(output : StreamResponse::PooledStreamOutput) : Bool
      return false unless @spare_output.nil? && !@is_over
      @spare_output = output
      true
    end

    # collar: none, called only by #take_response; the spare and slot cases of spare_output_safety_spec.cr and request_slot_http2_fuzz_spec.cr drive it
    private def new_response(stream : Stream) : StreamResponse
      {% if compare_versions(Crystal::VERSION, "1.22.0") >= 0 %}
        if pool = @request_slot_pool
          source = @request_slot_source || raise Amber::Server::RequestSlotLease::StateError.new("A connection with a slot pool has no slot source")
          return StreamResponse.new(stream, StreamResponse::SlotStreamOutput.new(stream, source))
        end
      {% end %}
      spare_output = @lock.synchronize do
        output = @spare_output
        @spare_output = nil
        output
      end
      # A spare was released cleanly, so its lease binds; one that did not
      # would be dropped.
      if spare_output && (generation = spare_output.bind_for(stream))
        return StreamResponse.new(stream, spare_output, spare_output.lease, generation)
      end
      @response_pool.take(stream)
    end

    # Releases the lease of every response a stream still holds once the
    # connection has ended, as a backstop to `Stream#serve`, which releases
    # its own on every path (design AC12, section 3.5). A handler still
    # running finds its response retired: its next write raises `IO::Error`.
    # Runs when the writer stops, which is when the connection is over even
    # while `#perform`'s fiber still serves a stream inline, and again when
    # `#perform` returns, for a response a stream took meanwhile.
    private def release_unfinished_responses : Nil
      list_of_responses = @lock.synchronize do
        list = @list_of_responses_in_flight.to_a
        @list_of_responses_in_flight.clear
        list
      end
      list_of_responses.each(&.retire)
    end

    # Copies request body bytes of *body* into *slice*: returns the count,
    # 0 at the end of the body, or nil when the caller must wait. The first
    # read of a body whose client sent `Expect: 100-continue` and is waiting
    # queues a 100 (Continue) response first, unless the final response has
    # begun.
    #
    # Called by `RequestBody#read` once its view is empty: the rest of the
    # oldest chunk moves into the view (`RequestBody#take_view_into`), so
    # this lock take, its credit and its hand-off check happen once per
    # DATA frame, not once per read. A chunk Mica lent is viewed only by
    # the inline tunnel's handler while it keeps the right to read: it
    # reads the socket again only once its view is empty, and a hand-off
    # meanwhile leaves the viewed buffer to the collector
    # (`#keep_inline_tunnel_view_valid`).
    #
    # So the hand-off check below runs once per DATA frame: when a second
    # stream opens, or a sender waits for window, while the inline tunnel's
    # handler works through one DATA frame that carries several messages,
    # reading is handed off once that frame's view drains (or by the
    # inline serve limit's sweep, whichever comes first), not at the
    # handler's next read.
    #
    # When nothing is there to read, the same lock take decides how to wait
    # (`#prepare_to_wait_for_request_data`), and this method waits
    # (`#wait_for_request_data`) before it returns nil: the inline tunnel's
    # handler then reads the socket itself, and the read that brings its
    # next DATA frame also moves it into the view
    # (`#take_inline_tunnel_view`). A message that arrives in one DATA frame
    # costs that handler two lock takes: this one and the read's.
    protected def read_request_body(body : RequestBody, stream : Stream, slice : Bytes) : Int32?
      count, must_read_socket = take_request_body_bytes(body, stream, slice)
      return count if count
      wait_for_request_data(stream, must_read_socket)
      nil
    end

    # The locked part of `#read_request_body`: returns the count copied into
    # *slice* (nil when there was none) and, with none, whether the caller
    # reads the socket itself to wait.
    private def take_request_body_bytes(body : RequestBody, stream : Stream, slice : Bytes) : {Int32?, Bool}
      count = nil
      must_read_socket = false
      has_outbound_bytes = false
      @lock.synchronize do
        if body.take_continue_request && !stream.has_sent_headers? && !stream.was_reset? && !@is_over && !@core.closed?
          @core.send_headers(stream.id, LIST_OF_CONTINUE_HEADERS, false)
          has_outbound_bytes = true
        end
        is_inline_tunnel = @stream_served_inline.same?(stream) && @inline_tunnel.same?(stream)
        count = body.take_view_into(slice, may_view_lent_bytes: is_inline_tunnel)
        credit = body.take_acknowledgement
        if credit > 0 && !@is_over
          @core.acknowledge_received_data(stream.id, credit)
          # The core sends WINDOW_UPDATE only once half a window is
          # consumed; a smaller credit queues nothing to wake the writer for.
          has_outbound_bytes ||= @core.outbound_bytes > 0
        end
        # The inline tunnel's handler goes back to its own work with these
        # bytes, so a reader fiber takes over when anything else needs
        # reading meanwhile: another stream, or a sender waiting for window.
        # A hand-off here leaves a lent view's buffer to the collector.
        if count && is_inline_tunnel
          hand_off_reading(stream) if @streams.size > 1 || !@list_of_streams_waiting_for_window.empty?
        end
        must_read_socket = prepare_to_wait_for_request_data(stream) unless count
      end
      wake_writer if has_outbound_bytes
      {count, must_read_socket}
    rescue error : ::Mica::HTTP2::ConnectionStateError
      raise StreamClosedError.new(error.message)
    end

    # Decides, under the lock and after `#read_request_body` found nothing
    # for *stream*, how its reader waits for request body bytes, the body's
    # end or a reset. Returns `true` when the reader reads the socket
    # itself (`#read_socket_for_inline_tunnel`).
    #
    # The handler of the inline tunnel, while it holds the right to read and
    # its tunnel is the connection's only stream, reads the socket itself
    # (one read, fed to the core). It first copies what the request bodies
    # have not read of the payloads lent from the last read
    # (`#keep_lent_request_bytes`), in this same lock take. With another
    # stream open, reading goes on in a reader fiber, so a server-side end
    # of the tunnel during that read (see `#end_inline_tunnel_read`) never
    # ends another stream's connection. A stream served inline that is no
    # tunnel only reads a body that has ended, so it never waits here; were
    # that to change, reading goes on in a reader fiber, since only a reader
    # could bring the bytes in.
    private def prepare_to_wait_for_request_data(stream : Stream) : Bool
      is_inline_tunnel = @inline_tunnel.same?(stream)
      if is_inline_tunnel && @stream_served_inline.same?(stream) && !@has_read_to_end && @streams.size == 1
        @is_tunnel_reading_socket = true
        # The inline serve limit counts only the handler's own work.
        @inline_serve_started_at = nil
        keep_lent_request_bytes
        true
      else
        # A no-op unless the reader serves *stream* itself.
        hand_off_reading(stream)
        @is_inline_tunnel_waiting = true if is_inline_tunnel
        false
      end
    end

    # Waits as `#prepare_to_wait_for_request_data` decided: reads the socket
    # once when *must_read_socket*, or else until *stream* is woken.
    private def wait_for_request_data(stream : Stream, must_read_socket : Bool) : Nil
      if must_read_socket
        read_socket_for_inline_tunnel
      else
        stream.wait_for_wakeup
        if @inline_tunnel.same?(stream)
          @lock.synchronize { @is_inline_tunnel_waiting = false }
        end
      end
    end

    # Reads the socket once in the inline tunnel's handler and feeds what
    # arrived to the core, as a reader fiber does. The same lock take moves
    # the tunnel's next DATA frame into its body's view and starts the
    # handler's work clock (`#take_inline_tunnel_view`). Another stream that
    # opens meanwhile gets a handler fiber; reading moves to a reader fiber
    # once the tunnel's handler goes back to its work. DATA that arrives
    # hands reading off again. The end of the socket marks the connection
    # read to the end, as it does for a reader fiber, and any other error
    # the read or the core raises reaches the handler: either way the read
    # completes there, with no reader handed off, and the teardown starts.
    private def read_socket_for_inline_tunnel : Nil
      has_read_bytes = false
      begin
        begin
          read_socket do |bytes, borrowed_buffer|
            receive(bytes, borrowed_buffer)
            has_read_bytes = true
          end
        rescue error : IO::Error
          Log.debug { "HTTP/2 connection read ended: #{error.message}" }
        end
      ensure
        # A read that fed the core has left the socket read already, under
        # the lock of `#receive`.
        end_inline_tunnel_socket_read unless has_read_bytes
      end
    end

    # Ends a read of the inline tunnel's handler that brought nothing to
    # the core: the socket ended, or the read or the core raised.
    # collar: none, the protected #read_request_body path starts outside this type. The #perform examples in reading_beside_inline_tunnel_spec.cr drive EOF and DATA over a real socket.
    private def end_inline_tunnel_socket_read : Nil
      orphaned = @lock.synchronize do
        @is_tunnel_reading_socket = false
        @has_read_to_end = true
        # If the upgrade block already returned, its reader relinquished
        # its generation in serve_inline. This read is the last reader.
        serve_ended = @inline_tunnel.nil? && !@stream_served_inline.nil?
        @stream_served_inline = nil if serve_ended
        start_inline_tunnel_clock(Time.instant) unless serve_ended
        abort_streams
        begin_closing("reading ended")
        serve_ended
      end
      wake_writer
      signal_reading_ended if orphaned
    end

    # Reads the socket once and yields the bytes that arrived; returns their
    # count, 0 at the end of the stream (without yielding). A socket that
    # can wait without a buffer (TLS: `PlaintextWait`) is waited on first,
    # and the bytes are read into a buffer borrowed from `BufferPool`, so a
    # connection waiting for its client holds no read buffer; the pool
    # takes no lock. Any other socket (h2c) reads into the connection's own
    # `ReadBuffer`, kept across reads.
    #
    # Mica lends the DATA payloads it parses from these bytes (see
    # `RequestBody#append`): before the next read, the fiber that holds the
    # right to read copies what the request bodies have not read yet, and
    # only then gives back (or overwrites) the buffer those payloads view
    # (`#keep_lent_request_bytes`, from `#keep_lent_bytes_before_read` or,
    # for the inline tunnel's handler, `#prepare_to_wait_for_request_data`).
    # The borrowed buffer is yielded with the bytes, so its fate is decided
    # by the fiber that read into it, never through connection state
    # another reader could change: a borrowed buffer that lent no payload
    # goes back from `#receive`'s lock take; one whose fate a raise left
    # undecided is left to the collector, never to the pool. A view that
    # must outlive the right to read gets its buffer to itself
    # (`#keep_inline_tunnel_view_valid`).
    private def read_socket(& : Bytes, Bytes? ->) : Int32
      if waiting_bytesize = PlaintextWait.wait_for_plaintext(@socket)
        return 0 if waiting_bytesize == 0
        buffer = BufferPool::INSTANCE.take(Math.min(waiting_bytesize, BufferPool::LARGE_BYTESIZE))
        count = read_into_borrowed_buffer(buffer, waiting_bytesize)
        return count if count == 0
        yield buffer[0, count], buffer
        count
      else
        read_buffer = @read_buffer
        buffer = read_buffer.bytes
        count = @socket.read(buffer)
        return count if count == 0
        # Sized for the next read before the bytes reach the core: once the
        # core has them, a hand-off may start a reader that reads into this
        # `ReadBuffer` while this fiber is still in the block. A buffer it
        # replaces stays alive while a payload views it.
        read_buffer.record_read(count)
        yield buffer[0, count], nil
        count
      end
    end

    # Reads at most *bytesize* bytes of the socket into *buffer*, borrowed
    # from `BufferPool`, and gives it back when the read brought nothing or
    # raised: no payload views it then.
    private def read_into_borrowed_buffer(buffer : Bytes, bytesize : Int32) : Int32
      count = begin
        @socket.read(buffer[0, Math.min(bytesize, buffer.size)])
      rescue error
        BufferPool::INSTANCE.give_back(buffer)
        raise error
      end
      BufferPool::INSTANCE.give_back(buffer) if count == 0
      count
    end

    # Copies what the request bodies have not read yet of the DATA payloads
    # Mica lent from the last read. Runs in a reader fiber, which holds the
    # right to read, before it reads the socket again. Only that fiber
    # changes the list of those bodies and the borrowed buffer held for
    # them, so an empty list with no buffer (no request body took a payload)
    # is seen without the lock.
    private def keep_lent_bytes_before_read : Nil
      return if @list_of_bodies_holding_lent_bytes.empty? && @lent_read_buffer.nil?
      @lock.synchronize { keep_lent_request_bytes }
    end

    # Returns the output the connection keeps for its next request, or nil
    # (for specs).
    protected def spare_output : StreamResponse::PooledStreamOutput?
      @lock.synchronize { @spare_output }
    end

    # Resets *stream* with *error_code*, unless it is already closed.
    #
    # Another fiber (a send that hit its stall timeout, say) may reset the
    # inline tunnel while its handler waits in its own read of the socket,
    # which only the client's next bytes or the socket's end can finish.
    # The tunnel is then the connection's only stream, so the connection
    # closes too (GOAWAY after the RST_STREAM) and the handler's read ends
    # at once (see `#end_inline_tunnel_read`): its handler sees the reset
    # as soon as it would in a fiber of its own, whatever the client does.
    protected def reset_stream(stream : Stream, error_code : ::Mica::HTTP2::ErrorCode) : Nil
      @lock.synchronize do
        return if stream.was_reset? || @is_over
        @core.reset_stream(stream.id, error_code)
        forget_stream(stream)
        stream.mark_reset
        abort_streams_with_goaway if @is_tunnel_reading_socket && @inline_tunnel.same?(stream)
      end
      wake_writer
    end

    # Ends *stream* once its handler is done, with *response* (nil when the
    # request was refused before it took one). It retires the response as
    # `#give_back_response` does, keeping a cleanly released output as the
    # connection's spare when *keeps_output*; credits the request body the
    # handler left unread (when the client is still sending one, the rest
    # is credited and dropped as it arrives, up to `DISCARD_LIMIT_BYTESIZE`);
    # gives the request's header list back to the core; and closes the
    # stream's wakeups. The lock is held once for all of it, not once per
    # step: an HTTP/1.1 request takes no such lock at all.
    # collar: none, called only by Stream#serve's ensure; every finish path is driven by request_slot_http2_fuzz_spec.cr and response_reuse_spec.cr, the tunnel hand-off by websocket_over_http2_spec.cr
    protected def finish_stream(stream : Stream, response : StreamResponse?, keeps_output : Bool) : Nil
      # A retired response writes nowhere; retiring it before taking the
      # lock is safe, as the backstop (`#release_unfinished_responses`)
      # may retire it again and that repeats nothing.
      output_to_keep = nil
      if response && (retired = response.retire)
        output, released_cleanly = retired
        output_to_keep = output if released_cleanly && keeps_output && output.is_a?(StreamResponse::PooledStreamOutput)
      end
      is_output_kept = false
      has_outbound_bytes = false
      @lock.synchronize do
        @list_of_responses_in_flight.delete(response) if response
        is_output_kept = keeps_as_spare_output?(output_to_keep) if output_to_keep
        if body = stream.request_body
          unread_bytesize = body.discard
          still_sending = body.accepts_data?
          unless @is_over
            # A handler can raise after END_STREAM. Mica retains credit for
            # that normal close, even if Amber then marks the stream reset.
            # For an actual reset Mica already returned the credit and this
            # acknowledgment does nothing (RFC 9113 §6.9.1).
            @core.acknowledge_received_data(stream.id, unread_bytesize) if unread_bytesize > 0
            @discarded_bytesize_by_stream_id[stream.id] = 0_i64 if still_sending && !stream.was_reset?
          end
          body.mark_aborted
        end
        # The request was built from these fields before the handler ran;
        # the core decodes the next header block into the same list.
        if list_of_request_headers = stream.take_list_of_request_headers
          @core.give_back_header_list(list_of_request_headers) unless @is_over
        end
        forget_stream(stream)
        close_when_idle
        stream.close_wakeup
        # A stream whose handler wrote its own frames leaves nothing queued;
        # waking the writer for it would only cost a fiber switch.
        has_outbound_bytes = @core.outbound_bytes > 0 || @is_closing
      end
      if output_to_keep && !is_output_kept
        @response_pool.give_back_output(output_to_keep)
      end
      wake_writer if has_outbound_bytes
    end

    # Runs the block under the connection's lock, for a stream's own state
    # that the connection also touches (its wakeup).
    protected def synchronize(&)
      @lock.synchronize { yield }
    end

    private def check_stream_open(stream : Stream) : Nil
      if @is_over || stream.was_reset? || @core.closed?
        raise StreamClosedError.new("HTTP/2 stream #{stream.id} is closed")
      end
    end

    private def forget_stream(stream : Stream) : Nil
      take_back_tunnel_send_credit
      @streams.delete(stream.id)
      @list_of_streams_waiting_for_window.delete(stream)
      @list_of_streams_waiting_for_queue.delete(stream)
    end

    # Reads the socket until it ends, feeding each chunk to the core. Once
    # the connection is over the bytes are dropped (`#receive` ignores
    # them), and reading goes on until the client closes or the writer
    # closes the socket at the end of its lingering close.
    #
    # The reader numbered *generation* holds the right to read until it
    # hands it off (`#hand_off_reading`) while serving a stream itself. It
    # returns `true` when it read until the end, `false` when it handed
    # reading to another fiber.
    private def run_reader(generation : Int32) : Bool
      if generation == 0 && !@list_of_early_bytes.empty?
        if stream = receive(@list_of_early_bytes)
          return false unless serve_inline(stream, generation)
        end
      end
      loop do
        # The inline tunnel's handler, reading in this fiber, saw the end.
        break if @has_read_to_end
        stream = nil
        keep_lent_bytes_before_read
        count = read_socket { |bytes, borrowed_buffer| stream = receive(bytes, borrowed_buffer) }
        break if count == 0
        if stream
          return false unless serve_inline(stream, generation)
        elsif hand_reading_back_to_inline_tunnel
          return false
        end
      end
      true
    rescue error : IO::Error
      Log.debug { "HTTP/2 connection read ended: #{error.message}" }
      true
    ensure
      # Only the reader that saw the end signals it, and starts the
      # teardown at once: when reading was handed off, the fiber that
      # called `#perform` may still be serving a stream, and the streams
      # waiting for window or queue room must not wait for it.
      is_last_reader = @lock.synchronize do
        is_current = @reader_generation == generation
        if is_current
          abort_streams
          begin_closing("reading ended")
        end
        is_current
      end
      if is_last_reader
        wake_writer
        signal_reading_ended
      end
    end

    # The writer may be lingering and perform may be waiting for the
    # reader that took over. Each has its own buffered notification.
    private def signal_reading_ended : Nil
      select
      when @reader_stopped.send(nil)
      else
      end
      select
      when @reading_ended.send(nil)
      else
      end
    end

    # Feeds *bytes* to the core, acts on its events, then starts a handler
    # fiber for each request that arrived and was not reset in the same read
    # (so HEADERS and RST_STREAM together never start one). Returns the one
    # request the reader serves itself (see `#serve_inline`), or nil.
    # *borrowed_buffer* is the buffer borrowed from `BufferPool` that
    # *bytes* view, if any (`#read_socket`).
    #
    # The handler fibers start, and the list of new streams is emptied,
    # under the same lock take that filled it: a hand-off may start another
    # reader as soon as the core has the bytes (`#take_inline_tunnel_view`,
    # or another fiber's right after the lock is released), and that
    # reader's `#receive` must never meet a stream this one is still
    # starting.
    #
    # A request that arrived whole (its body, if any, ended) while no other
    # stream is open is served by the reader itself, as HTTP/1.1 serves a
    # request in the connection's fiber: no handler fiber starts, and no
    # fiber switch separates the request from its response. So is a
    # CONNECT alone on its connection (a WebSocket), whose handler then
    # reads the socket itself. Should that stream have to wait (for
    # flow-control window, room in the outbound queue), or its handler run
    # longer than the inline serve limit (`INLINE_SERVE_LIMIT` by default)
    # away from reading, reading goes on in a new fiber, so the connection
    # never stops reading for long. Every other request gets its own
    # handler fiber.
    private def receive(bytes : Bytes, borrowed_buffer : Bytes? = nil) : Stream?
      has_outbound_bytes = false
      stream_to_serve_inline = nil
      idle_read_buffer = nil
      @lock.synchronize do
        # The inline tunnel's handler reading the socket itself leaves that
        # read here, so a hand-off may follow this lock take.
        is_tunnel_read = @is_tunnel_reading_socket
        @is_tunnel_reading_socket = false
        if @is_over
          resume_reading_after_tunnel_serve_ended if is_tunnel_read
          return nil
        end
        now = Time.instant
        @last_received_at = now
        @liveness_ping_sent_at = nil
        was_stalled = !@incomplete_input_since.nil?
        # Abuse windows (resets, control frames) follow the clock.
        @core.tick(now - @started_at)
        if is_tunnel_read && take_lone_tunnel_frame(bytes, borrowed_buffer, now)
          has_outbound_bytes = @core.outbound_bytes > 0 || @is_closing
          next
        end
        take_back_tunnel_send_credit
        @core.receive_data(bytes) { |event| apply(event) }
        # Decided before any hand-off below, so a view that must outlive the
        # right to read finds its buffer held (`#keep_inline_tunnel_view_valid`).
        idle_read_buffer = hold_or_give_back_read_buffer(borrowed_buffer) if borrowed_buffer
        @incomplete_input_since = @core.partial_frame_buffered? ? (@incomplete_input_since || now) : nil
        # A frame left unfinished starts the header timeout, nearer than
        # the deadline the watchdog sleeps toward. (A first open stream's
        # PING timeout never is: see `#check_deadlines`.)
        wake_watchdog if !was_stalled && @incomplete_input_since
        take_inline_tunnel_view(now) if is_tunnel_read
        has_outbound_bytes = @core.outbound_bytes > 0 || @is_closing
        # A read of the inline tunnel's handler serves nothing inline: its
        # caller (`#read_socket_for_inline_tunnel`) goes back to the tunnel.
        stream_to_serve_inline = take_stream_to_serve_inline(now) unless is_tunnel_read
        start_handlers_of_new_streams(stream_to_serve_inline)
        resume_reading_after_tunnel_serve_ended if is_tunnel_read
      end
      BufferPool::INSTANCE.give_back(idle_read_buffer) if idle_read_buffer
      wake_writer if has_outbound_bytes
      stream_to_serve_inline
    end

    # Takes a read of the inline tunnel's handler that brought exactly one
    # plain DATA frame for the tunnel (one WebSocket message, most often)
    # straight into the empty view of its body, and returns `true`. The core
    # makes the same checks and credits the same bytes as for any DATA frame
    # (`Mica::HTTP2::Connection#receive_lone_data_frame`), without an event,
    # and `#apply` and `#take_inline_tunnel_view` would leave the same view,
    # clock and credit.
    #
    # The connection holds *borrowed_buffer* (TLS), which the view lies in,
    # until the next read or a hand-off, as it does for payloads request
    # bodies view; with none (h2c) the view lies in the `ReadBuffer`, which
    # a hand-off replaces (`#keep_inline_tunnel_view_valid`).
    #
    # Returns `false`, having changed nothing, for any other read, or when a
    # sender waiting for window needs a reader. Runs under the lock of that
    # read (see `#receive`), which the handler began with its tunnel the
    # connection's only stream (`#prepare_to_wait_for_request_data`); only
    # that read could have brought another, and nothing hands reading off
    # during it.
    # collar: none, needs a live connection; inline_tunnel_read_spec.cr drives it
    private def take_lone_tunnel_frame(bytes : Bytes, borrowed_buffer : Bytes?, now : Time::Instant) : Bool
      tunnel = @inline_tunnel
      return false unless tunnel && @list_of_streams_waiting_for_window.empty?
      body = tunnel.request_body
      return false unless body && body.can_view_next_bytes?
      payload = @core.receive_lone_data_frame(bytes, tunnel.id)
      return false unless payload
      body.view_lent_bytes(payload)
      @lent_read_buffer = borrowed_buffer
      start_inline_tunnel_clock(now)
      true
    end

    private def serve_stream(stream : Stream) : Nil
      stream.serve(@handler)
    end

    # Starts a handler fiber for each stream the last read opened, except
    # *stream_to_serve_inline* and those reset in the same read, and empties
    # the list. Runs under the lock of that read (see `#receive`).
    # collar: none, requires a live connection's locked read. reading_beside_inline_tunnel_spec.cr checks that a stream opened during a tunnel read starts exactly once.
    private def start_handlers_of_new_streams(stream_to_serve_inline : Stream?) : Nil
      @list_of_new_streams.each do |stream|
        next if stream.was_reset? || stream.same?(stream_to_serve_inline)
        spawn(name: "amber.http2.stream") { @serve_stream.call(stream) }
      end
      @list_of_new_streams.clear
    end

    # Starts a reader once a read of the inline tunnel's handler ends after
    # the tunnel's inline serve did: a fiber the upgrade block started was
    # reading the tunnel's body when the block returned, so `#serve_inline`
    # left the right to read with that read (two fibers never read at once)
    # and the reader that served the tunnel ended. A no-op otherwise. Runs
    # under the lock, once the read's bytes are applied.
    private def resume_reading_after_tunnel_serve_ended : Nil
      hand_off_reading if @inline_tunnel.nil?
    end

    # Decides, under the lock of the read that brought them, whether request
    # bodies view payloads Mica lent from *buffer*, borrowed from
    # `BufferPool`. If they do, the connection holds it until
    # `#keep_lent_request_bytes` copied what they had not read, and nil is
    # returned; if not, *buffer* is returned for the caller to give back
    # once the lock is released.
    private def hold_or_give_back_read_buffer(buffer : Bytes) : Bytes?
      return buffer if @list_of_bodies_holding_lent_bytes.empty?
      @lent_read_buffer = buffer
      nil
    end

    # Moves the inline tunnel's next DATA frame, which the read of its own
    # handler just brought, into its body's view, as the handler's next
    # `#read_request_body` would, and credits it; then starts the handler's
    # work clock (`#start_inline_tunnel_clock`). So the read and the view
    # share one lock take, and the handler's next reads copy from the view
    # with none. Runs under the lock of that read, in the fiber reading the
    # tunnel's body (the only one that touches the view), which holds the
    # right to read: no hand-off happens while it reads the socket
    # (`#hand_off_reading`). Hands reading off, as the handler's next read
    # would, when another stream opened or a sender waits for window.
    private def take_inline_tunnel_view(now : Time::Instant) : Nil
      start_inline_tunnel_clock(now)
      tunnel = @inline_tunnel
      return unless tunnel && @stream_served_inline.same?(tunnel)
      body = tunnel.request_body
      return unless body && body.take_view(may_view_lent_bytes: true)
      credit = body.take_acknowledgement
      @core.acknowledge_received_data(tunnel.id, credit) if credit > 0
      hand_off_reading(tunnel) if @streams.size > 1 || !@list_of_streams_waiting_for_window.empty?
    end

    # Returns the one new stream the reader may serve itself, marked as
    # served inline, or nil. A CONNECT (a WebSocket, say) is served inline
    # too, its body still open: its handler reads the socket whenever its
    # read would wait (`#wait_for_request_data`), and the inline serve limit
    # counts only its time away from reading. None is served inline while
    # a stream already is (a read of the inline tunnel's handler). Runs
    # under the lock.
    private def take_stream_to_serve_inline(now : Time::Instant) : Stream?
      return nil unless @list_of_new_streams.size == 1 && @streams.size == 1 && !@is_closing
      return nil if @stream_served_inline || @inline_tunnel
      stream = @list_of_new_streams.first
      return nil if stream.was_reset?
      if stream.asks_for_a_tunnel?
        @inline_tunnel = stream
      elsif body = stream.request_body
        return nil unless body.has_ended?
      end
      @stream_served_inline = stream
      @inline_serve_count &+= 1
      start_inline_serve_clock(now)
      stream
    end

    # Starts timing, at *now*, the reader's own work on the stream it serves
    # inline: a new inline serve, or reading handed back to the inline
    # tunnel's handler (its returns to work after a read of its own are
    # timed by `#start_inline_tunnel_clock` instead). The watchdog must look
    # at it within the inline serve limit, so it hands reading off in time,
    # and is asked to unless it already will (on a busy connection it polls
    # that often). Runs under the lock.
    private def start_inline_serve_clock(now : Time::Instant) : Nil
      @inline_serve_started_at = now
      limit_at = now + @inline_serve_limit
      due_at = @watchdog_due_at
      return if due_at && due_at <= limit_at
      DeadlineWatchdog::INSTANCE.check_at(self, limit_at)
      @watchdog_due_at = limit_at
    end

    # Starts timing, at *now*, the inline tunnel's handler going back to its
    # work after a read of its own. Unlike `#start_inline_serve_clock` it
    # queues no watchdog check of this connection: the handler goes back to
    # its work after almost every read, one per inbound WebSocket message,
    # and a check per read cost a queue push, a watchdog wakeup and a timer
    # syscall each. The connection lists itself with `InlineTunnelSweep`
    # instead, unless it is listed already, and the sweep looks at the clock
    # (`#check_inline_tunnel_clock`), so reading is still handed off once
    # the handler works past the inline serve limit, at most
    # `InlineTunnelSweep::INTERVAL` late. Runs under the lock.
    private def start_inline_tunnel_clock(now : Time::Instant) : Nil
      @inline_serve_started_at = now
      return if @is_listed_in_inline_tunnel_sweep
      @is_listed_in_inline_tunnel_sweep = true
      InlineTunnelSweep::INSTANCE.list_at_work(self)
    end

    # :nodoc:
    #
    # Called by `InlineTunnelSweep`: hands reading off when the inline
    # tunnel's handler has worked past the inline serve limit since its last
    # read of its own. Returns `true` while the handler is at work within the
    # limit, so the sweep keeps the connection listed; otherwise marks the
    # connection unlisted, under the lock, so its handler's next return to
    # work lists it again.
    # collar: none, called only by InlineTunnelSweep#check_deadlines_for_watchdog; the inline serve limit cases of websocket_over_http2_spec.cr drive it
    def check_inline_tunnel_clock : Bool
      @lock.synchronize do
        # Unlisted first, so a check that raises (the sweep then drops the
        # connection) leaves the connection free to list itself again.
        @is_listed_in_inline_tunnel_sweep = false
        started_at = @inline_serve_started_at
        # The handler is at work: it serves its tunnel inline and is not
        # back in its own socket read.
        if started_at && @inline_tunnel && @stream_served_inline && !@is_over && !@is_tunnel_reading_socket
          if Time.instant - started_at < @inline_serve_limit
            @is_listed_in_inline_tunnel_sweep = true
            return true
          end
          hand_off_reading
        end
        false
      end
    end

    # Returns the time the watchdog will next check this connection, or nil
    # (for specs).
    protected def watchdog_due_at : Time::Instant?
      @lock.synchronize { @watchdog_due_at }
    end

    # Serves *stream* in the fiber of the reader numbered *generation*, then
    # clears the inline mark. Returns `true` when this fiber still holds the
    # right to read: no hand-off happened, or the right came back to the
    # inline tunnel (`#hand_reading_back_to_inline_tunnel`). In the second
    # case no reader's number is current, so this fiber takes its own back.
    # Returns `false` while a fiber the tunnel's upgrade block started is
    # still in its own read of the socket: that read keeps the right.
    # collar: none, requires the live socket's reader. inline_tunnel_read_spec.cr checks handoff and the next message after the reader takes ownership back.
    private def serve_inline(stream : Stream, generation : Int32) : Bool
      begin
        @serve_stream.call(stream)
      rescue error
        # Reported as a handler fiber's crash would be, without ending the
        # reader.
        Log.error(exception: error) { "HTTP/2 stream #{stream.id}: serving failed" }
      end
      @lock.synchronize do
        if @inline_tunnel.same?(stream)
          # A fiber the handler started may still read the body's view.
          keep_inline_tunnel_view_valid
          @inline_tunnel = nil
        end
        @is_inline_tunnel_waiting = false
        if !@stream_served_inline.same?(stream)
          false
        elsif @is_tunnel_reading_socket
          # A fiber the upgrade block started still reads the socket for
          # the tunnel's body: the right to read stays with that read, which
          # starts a reader after applying bytes or signals completion
          # itself at EOF. No reader's number is current until then.
          @reader_generation += 1
          false
        else
          @stream_served_inline = nil
          @reader_generation = generation
          true
        end
      end
    end

    # Starts a new reader fiber when the reader is busy serving a stream
    # itself (*stream*, or any stream when nil), so the connection goes on
    # reading while that stream waits or works. Runs under the lock.
    #
    # Nothing is handed off while the inline tunnel's handler reads the
    # socket: it brings in what a waiting stream needs, and two fibers never
    # read at once.
    private def hand_off_reading(stream : Stream? = nil) : Nil
      served_inline = @stream_served_inline
      return unless served_inline
      return if stream && !served_inline.same?(stream)
      return if @is_tunnel_reading_socket || @has_read_to_end
      @stream_served_inline = nil
      keep_inline_tunnel_view_valid
      @reader_generation += 1
      generation = @reader_generation
      spawn(name: "amber.http2.reader") { run_reader(generation) }
    end

    # Keeps the inline tunnel's view valid once its handler loses the right
    # to read (a hand-off, the end of its inline serve): when the view may
    # point into a read buffer Mica lent, the connection leaves that buffer
    # to the collector, which frees it once the view is gone, and reads
    # into another. A borrowed buffer it holds (`@lent_read_buffer`) never
    # goes back to `BufferPool`; otherwise the bytes were read into the
    # `ReadBuffer`, which a new one replaces. Runs under the lock, before
    # any other fiber may read the socket. A hand-off is rare (a second
    # stream, a send waiting for window, a handler working past the inline
    # serve limit), so the buffer it costs is too.
    private def keep_inline_tunnel_view_valid : Nil
      body = @inline_tunnel.try &.request_body
      return unless body && body.may_view_lent_bytes?
      body.forget_lent_view
      if @lent_read_buffer
        @lent_read_buffer = nil
      else
        @read_buffer = ReadBuffer.new
      end
    end

    # Gives the right to read back to the inline tunnel's handler when it is
    # alone on the connection again and waits for bytes of its tunnel, so
    # it reads the socket itself and this reader fiber ends. Returns `true`
    # when it did.
    private def hand_reading_back_to_inline_tunnel : Bool
      # Read without the lock first, as a hint: every read of a connection
      # with no waiting inline tunnel stays lock-free here, and a stale
      # value only moves the hand-back to the next read.
      return false unless @is_inline_tunnel_waiting
      @lock.synchronize do
        tunnel = @inline_tunnel
        return false unless tunnel && @is_inline_tunnel_waiting && @stream_served_inline.nil?
        return false unless @streams.size == 1 && @streams[tunnel.id]?.same?(tunnel)
        return false unless @list_of_streams_waiting_for_window.empty? && @list_of_streams_waiting_for_queue.empty?
        return false if @is_closing || @is_draining || @is_over
        @stream_served_inline = tunnel
        start_inline_serve_clock(Time.instant)
        # No reader's number is current until the tunnel's fiber takes its
        # own back (`#serve_inline`).
        @reader_generation += 1
        tunnel.wake
        true
      end
    end

    # Acts on one event of the core. Runs under the lock.
    private def apply(event : ::Mica::HTTP2::Event) : Nil
      if event.is_a?(::Mica::HTTP2::RequestReceived)
        stream = Stream.new(self, event.stream_id, event.headers, !event.end_stream?)
        @streams[event.stream_id] = stream
        @highest_stream_id = Math.max(@highest_stream_id, event.stream_id)
        @list_of_new_streams << stream
      elsif event.is_a?(::Mica::HTTP2::DataReceived)
        accept_request_data(event)
      elsif event.is_a?(::Mica::HTTP2::StreamEnded)
        @discarded_bytesize_by_stream_id.delete(event.stream_id)
        if stream = @streams[event.stream_id]?
          stream.request_body.try &.mark_ended
          stream.wake
        end
      elsif event.is_a?(::Mica::HTTP2::StreamReset)
        @discarded_bytesize_by_stream_id.delete(event.stream_id)
        if stream = @streams[event.stream_id]?
          forget_stream(stream)
          stream.mark_reset
        end
      elsif event.is_a?(::Mica::HTTP2::WindowUpdated)
        if event.stream_id == 0
          wake_streams_waiting_for_window
        elsif stream = @streams[event.stream_id]?
          @list_of_streams_waiting_for_window.delete(stream)
          stream.wake_sender
        end
      elsif event.is_a?(::Mica::HTTP2::SettingsChanged)
        @has_received_settings = true
        wake_streams_waiting_for_window
      elsif event.is_a?(::Mica::HTTP2::PingAcknowledged)
        send_final_goaway if event.opaque == DRAIN_PING_OPAQUE
      elsif event.is_a?(::Mica::HTTP2::ConnectionTerminated)
        if @core.closed? || !event.error_code.no_error?
          # A connection error (ours or the client's): the core queued its
          # GOAWAY; open streams cannot finish.
          abort_streams
          begin_closing("connection error #{event.error_code}", is_forced: true)
        else
          # The client sent GOAWAY NO_ERROR: it opens no more streams, and
          # the open ones finish.
          @is_draining = true
          @has_sent_final_goaway = true
          close_when_idle
        end
      end
    end

    private def accept_request_data(event : ::Mica::HTTP2::DataReceived) : Nil
      stream_id = event.stream_id
      stream = @streams[stream_id]?
      body = stream.try &.request_body
      padding_bytesize = event.flow_controlled_length - event.data.size
      if stream && body && body.accepts_data?
        unless body.listed_for_lent_bytes?
          body.listed_for_lent_bytes = true
          @list_of_bodies_holding_lent_bytes << body
        end
        body.append(event.data)
        @core.acknowledge_received_data(stream_id, padding_bytesize) if padding_bytesize > 0
        body.mark_ended if event.end_stream?
        stream.wake
      else
        discard_request_data(stream_id, event.flow_controlled_length, event.end_stream?)
      end
    end

    # Copies what the request bodies have not read yet of the DATA payloads
    # Mica lent from the read buffer, before the next socket read
    # overwrites it. A body its handler drained (a WebSocket's, read
    # message by message) copies nothing. Runs under the lock, in the fiber
    # that holds the right to read.
    private def keep_lent_request_bytes : Nil
      list_of_bodies = @list_of_bodies_holding_lent_bytes
      unless list_of_bodies.empty?
        list_of_bodies.each do |body|
          body.keep_lent_bytes
          body.listed_for_lent_bytes = false
        end
        list_of_bodies.clear
      end
      # No payload views the borrowed buffer any longer.
      if lent_read_buffer = @lent_read_buffer
        @lent_read_buffer = nil
        BufferPool::INSTANCE.give_back(lent_read_buffer)
      end
    end

    # Credits back DATA nobody will read. A stream whose handler finished
    # before its body did is reset with NO_ERROR once it has sent
    # `DISCARD_LIMIT_BYTESIZE` more.
    private def discard_request_data(stream_id : Int32, flow_controlled_length : Int32, ends_stream : Bool) : Nil
      @core.acknowledge_received_data(stream_id, flow_controlled_length) if flow_controlled_length > 0
      discarded_bytesize = @discarded_bytesize_by_stream_id[stream_id]?
      return unless discarded_bytesize
      if ends_stream
        @discarded_bytesize_by_stream_id.delete(stream_id)
        return
      end
      discarded_bytesize += flow_controlled_length
      if discarded_bytesize > DISCARD_LIMIT_BYTESIZE
        @discarded_bytesize_by_stream_id.delete(stream_id)
        @core.reset_stream(stream_id, ::Mica::HTTP2::ErrorCode::NoError)
      else
        @discarded_bytesize_by_stream_id[stream_id] = discarded_bytesize
      end
    end

    private def send_final_goaway : Nil
      return if @has_sent_final_goaway || @core.closed?
      @has_sent_final_goaway = true
      @core.close
      close_when_idle
    end

    # Closes the connection once a drain's final GOAWAY is out and no stream
    # is left. Runs under the lock.
    private def close_when_idle : Nil
      return unless @is_draining && @has_sent_final_goaway && @streams.empty?
      begin_closing("drained")
    end

    # Marks the connection as closing: once woken, the writer sends what is
    # queued, then closes the socket, which ends the reader. A close
    # *is_forced* (a timeout, an abort, an error) has the watchdog shut the
    # socket down if the writer has not finished within
    # `CLOSE_GRACE_PERIOD`; a close in good order is bounded by the write
    # and drain timeouts instead. Runs under the lock.
    private def begin_closing(reason : String, is_forced : Bool = false) : Nil
      take_back_tunnel_send_credit
      unless @is_closing
        Log.debug { "HTTP/2 connection closing: #{reason}" }
        @is_closing = true
      end
      @forced_close_started_at ||= Time.instant if is_forced
      wake_watchdog
    end

    private def abort_streams : Nil
      @streams.each_value(&.mark_reset)
      @streams.clear
      @list_of_streams_waiting_for_window.clear
      @list_of_streams_waiting_for_queue.clear
    end

    # Resets every open stream, then queues GOAWAY NO_ERROR naming the last
    # stream accepted and closes. Runs under the lock.
    private def abort_streams_with_goaway : Nil
      unless @core.closed?
        @streams.each_value do |stream|
          @core.reset_stream(stream.id, ::Mica::HTTP2::ErrorCode::Cancel)
        end
        @core.close(::Mica::HTTP2::ErrorCode::NoError, @highest_stream_id)
      end
      abort_streams
      begin_closing("streams reset", is_forced: true)
      end_inline_tunnel_read
    end

    # Ends the inline tunnel handler's wait in its own read of the socket
    # at once, when the server ends the tunnel's stream or the connection
    # (a reset, an abort, an expired deadline): it shuts the read side of
    # the TCP socket under the connection down, so the read sees the end
    # and the handler finds its stream reset, as it would in a fiber of its
    # own. The write side stays open for the last frames (the GOAWAY).
    # Without this, the read would last until the client's next bytes or
    # the writer's close after `LINGER_PERIOD`. Runs under the lock.
    private def end_inline_tunnel_read : Nil
      return unless @is_tunnel_reading_socket
      tcp_socket = @tcp_socket
      return unless tcp_socket.is_a?(::Socket)
      tcp_socket.close_read
    rescue error : Socket::Error
      Log.debug { "HTTP/2 connection shutdown (read) for the inline tunnel: #{error.message}" }
    end

    private def wake_streams_waiting_for_window : Nil
      return if @list_of_streams_waiting_for_window.empty?
      @list_of_streams_waiting_for_window.each(&.wake_sender)
      @list_of_streams_waiting_for_window.clear
    end

    # Starts a writer fiber, unless a fiber holds the right to write, when
    # the core has bytes queued or the connection is closing (the writer
    # then closes the socket).
    private def wake_writer : Nil
      @lock.synchronize { start_writer }
    end

    # As `#wake_writer`, under the lock. The writer fiber holds the right to
    # write from its start, so no second one starts meanwhile.
    private def start_writer : Nil
      return unless @is_closing || @core.outbound_bytes > 0
      return unless take_right_to_write
      spawn(name: "amber.http2.writer") { run_writer }
    end

    # Takes the right to write for the calling fiber and returns `true`,
    # unless another fiber holds it or the teardown began. Runs under the
    # lock.
    #
    # The caller wants the writer (bytes are queued, or the connection
    # closes). While another fiber holds the right, that fiber is asked for
    # it in the same atomic operation (`SocketWriteRight#take_or_ask`): a
    # queued writer looks at the core's queue again under the lock before it
    # gives the right up, and a direct sender, which gives it up without the
    # lock, learns in that one operation that it was asked
    # (`SocketWriteRight#give_up`). No queued byte is left without a writer.
    private def take_right_to_write : Bool
      !@has_begun_teardown && @write_right.take_or_ask
    end

    # Has the process-wide watchdog check this connection now: a nearer
    # deadline appeared (input stalls inside a frame, a drain starts, or
    # closing begins; an inline serve asks for its own check, see
    # `#start_inline_serve_clock`). Runs under the lock.
    private def wake_watchdog : Nil
      DeadlineWatchdog::INSTANCE.check_at(self, Time.instant)
    end

    # Writes what the core queued, holding the right to write from its
    # start; once nothing is left it ends, or, when the connection is
    # closing, closes the socket (`#tear_down`).
    # collar: none, the writer fiber of a live connection; its teardown (spare returned, backstop run) is driven by spare_output_safety_spec.cr, response_reuse_spec.cr and request_slot_http2_fuzz_spec.cr
    private def run_writer : Nil
      must_tear_down = begin
        write_queued_bytes
      rescue error : IO::Error
        Log.debug { "HTTP/2 connection write ended: #{error.message}" }
        give_up_writing(error)
      rescue error
        # Not a closed or timed-out socket: a TLS failure that is no
        # `IO::Error`, or a bug in the write path. The connection still
        # closes, so `#perform` returns and the server lets it go.
        Log.error(exception: error) { "HTTP/2 connection write failed" }
        give_up_writing(error)
      end
      tear_down if must_tear_down
    end

    # Starts `#tear_down` in a writer fiber of its own, for a direct sender
    # whose write failed: it raises to its caller instead. A method of its
    # own, so the block's closure is made only when a write fails, not at
    # every direct send (a closure in a `rescue` is allocated when its
    # method is entered).
    private def tear_down_in_writer_fiber : Nil
      spawn(name: "amber.http2.writer") { tear_down }
    end

    # Ends the connection; no frame is written after this. Closes the
    # socket lingering, gives the spare output back to the server's pool
    # and runs the block given to `#when_over`. Runs once, in the fiber
    # that took the last right to write of a closing connection.
    private def tear_down : Nil
      spare_output = @lock.synchronize do
        @is_over = true
        abort_streams
        output = @spare_output
        @spare_output = nil
        output
      end
      # The spare output and its buffer go back to the server's pool.
      @response_pool.give_back_output(spare_output) if spare_output
      close_socket_lingering
      # The connection is over now, even while the fiber that called
      # `#perform` still serves a stream inline: that stream's handler may
      # run on, so the backstop retires every response still held here
      # rather than after `#perform`'s own fiber is free again.
      release_unfinished_responses
      if when_over = @when_over
        when_over.call
      end
    ensure
      # `#shut_down` waits for this, whatever went wrong above.
      @writer_stopped.send(nil)
    end

    # Runs the block once the connection is over (its socket closed),
    # which can be before `#perform` returns: a handler served inline in
    # `#perform`'s fiber may still be running. The server stops counting
    # the connection then.
    def when_over(&block : -> Nil) : Nil
      @when_over = block
    end

    # Writes and flushes what the core has queued, until nothing is left.
    # One fiber writes at a time: when another holds the right, it returns
    # at once, and that fiber takes these bytes too before it lets go. A
    # sender (a handler queuing its frames) calls this, which for a stream
    # served inline is the reader's fiber; there the watchdog hands reading
    # off once the inline serve limit passes. The reader acting on frames
    # and the watchdog call `#wake_writer` instead, since a reader blocked
    # on a socket write could wait forever on a client that is itself
    # blocked writing. A write that raises anything gives up the right and
    # closes the connection, then raises on to the sender.
    # collar: none, needs a live connection; every spec that sends over HTTP/2 drives it, direct_send_race_spec.cr its races
    protected def write_outbound : Nil
      @lock.synchronize do
        return unless take_right_to_write
      end
      must_tear_down = begin
        write_queued_bytes
      rescue error
        spawn(name: "amber.http2.writer") { tear_down } if give_up_writing(error)
        raise error
      end
      # The connection closed meanwhile: its socket closes in a fiber of its
      # own, so this sender does not wait for the client to close.
      spawn(name: "amber.http2.writer") { tear_down } if must_tear_down
    end

    # Writes what the core queued, holding the right to write, until nothing
    # is left; then gives the right up. Returns `true` when the connection
    # is closing by then: the caller tears it down.
    private def write_queued_bytes : Bool
      loop do
        outbound, must_tear_down = take_queued_bytes
        return must_tear_down if outbound.empty?
        @socket.write(outbound)
        @socket.flush
      end
    end

    # Gives up the right to write after a failed write and closes the
    # connection by force. Returns `true` when the caller must tear it down.
    private def give_up_writing(error : Exception) : Bool
      @lock.synchronize do
        return_send_credit_to_core(*@write_right.give_up_and_take_back_credit)
        # The right to write is given up here, so the writer's buffer goes
        # back with it.
        give_back_outbound_copy
        begin_closing("write failed: #{error.message}", is_forced: true)
        take_teardown
      end
    end

    # Returns `true`, once, when the connection is closing: the caller tears
    # it down, and no fiber writes after that. Runs under the lock.
    private def take_teardown : Bool
      return false if @has_begun_teardown || !@is_closing
      @has_begun_teardown = true
    end

    # Copies what the core has queued into the writer's own buffer, so the
    # socket write runs without the lock, and lets waiting handlers queue
    # more. With nothing queued, it gives up the right to write and returns
    # an empty slice, with `true` when the caller must tear the connection
    # down (see `#take_teardown`).
    private def take_queued_bytes : {Bytes, Bool}
      @lock.synchronize do
        copy = Bytes.empty
        # The core reuses its buffer, so the bytes are copied out under the
        # lock and written without it.
        @core.data_to_send do |queued|
          if @outbound_copy.size < queued.size
            give_back_outbound_copy
            @outbound_copy = BufferPool::INSTANCE.take(queued.size)
          end
          copy = @outbound_copy[0, queued.size]
          copy.copy_from(queued)
        end
        @queued_bytesize = 0
        unless @list_of_streams_waiting_for_queue.empty?
          @list_of_streams_waiting_for_queue.each(&.wake_sender)
          @list_of_streams_waiting_for_queue.clear
        end
        must_tear_down = false
        if copy.empty?
          @write_right.give_up_with_nothing_to_write
          # The writer lets go of its buffer with the right to write, so a
          # connection at rest keeps none.
          give_back_outbound_copy
          must_tear_down = take_teardown
        end
        {copy, must_tear_down}
      end
    end

    # Gives the writer's buffer back to `BufferPool`. Runs under the lock,
    # in the fiber that holds the right to write.
    private def give_back_outbound_copy : Nil
      return if @outbound_copy.empty?
      BufferPool::INSTANCE.give_back(@outbound_copy)
      @outbound_copy = Bytes.empty
    end

    # Half-closes the connection (a TCP or UNIX socket shuts down its write
    # side; a TLS socket sends close_notify, then does the same), so the
    # client reads every frame and then the end, waits for the reader to see the client close (or for the linger
    # bound: the write timeout after a close in good order, `LINGER_PERIOD`
    # after a forced one), then closes. Closing while frames still wait in
    # the kernel's send buffer, with a late client frame unread, would make
    # the kernel reset the connection and discard those frames.
    private def close_socket_lingering : Nil
      socket = @socket
      has_shut_down_socket = false
      linger_bound = @policy.write_timeout
      @lock.synchronize do
        has_shut_down_socket = @has_shut_down_socket
        linger_bound = LINGER_PERIOD if @forced_close_started_at
      end
      if socket.responds_to?(:close_write) && !has_shut_down_socket
        begin
          socket.close_write
          select
          when @reader_stopped.receive
          when timeout(linger_bound)
            Log.debug { "HTTP/2 connection: the client did not close within #{linger_bound}" }
          end
        rescue error : IO::Error
          Log.debug { "HTTP/2 connection half-close: #{error.message}" }
        end
      end
      close_socket
    end

    private def close_socket : Nil
      @socket.close
    rescue error : IO::Error
      Log.debug { "HTTP/2 connection close: #{error.message}" }
    end

    # Shuts both directions of the socket down without closing it, so a
    # fiber blocked reading or writing it wakes with an error at once while
    # the writer still owns the close. A TLS socket offers no shutdown; its
    # blocked writes end at the socket's write timeout instead. Runs under
    # the lock.
    private def shut_down_socket : Nil
      return if @has_shut_down_socket
      @has_shut_down_socket = true
      socket = @socket
      return unless socket.is_a?(::Socket)
      Log.debug { "HTTP/2 connection did not close within #{CLOSE_GRACE_PERIOD}: shutting its socket down" }
      begin
        socket.close_read
      rescue error : Socket::Error
        Log.debug { "HTTP/2 connection shutdown (read): #{error.message}" }
      end
      begin
        socket.close_write
      rescue error : Socket::Error
        Log.debug { "HTTP/2 connection shutdown (write): #{error.message}" }
      end
    end

    # Closes the connection once the reader is done, and waits for its
    # teardown.
    private def shut_down : Nil
      @lock.synchronize do
        abort_streams
        begin_closing("reading ended")
        start_writer
      end
      @writer_stopped.receive
      DeadlineWatchdog::INSTANCE.forget(self)
    end

    # :nodoc:
    #
    # Called by `DeadlineWatchdog`: acts on every deadline that has passed,
    # starts the writer for the frames that queued, and returns how long
    # until the next check, or nil once the connection is over.
    def check_deadlines_for_watchdog : Time::Span?
      @lock.synchronize do
        pause = check_deadlines
        @watchdog_due_at = pause ? Time.instant + pause : nil
        start_writer
        pause
      end
    end

    # Acts on every deadline that has passed and returns how long to wait
    # for the next one, or nil once the connection is over. Runs under the
    # lock.
    private def check_deadlines : Time::Span?
      return nil if @is_over
      now = Time.instant
      if forced_close_started_at = @forced_close_started_at
        left = CLOSE_GRACE_PERIOD - (now - forced_close_started_at)
        return Math.max(left, SHORTEST_WATCHDOG_PAUSE) if left > Time::Span.zero
        # The writer could not finish: a client that takes no bytes.
        shut_down_socket
        return nil
      end
      if @is_closing
        # Closing in good order: the last frames go out however slowly the
        # client reads, within the drain timeout when a drain is on. The
        # watchdog stays up until the connection is over, so a later forced
        # close (an abort) still gets its grace period.
        drain_started_at = @drain_started_at
        return @policy.idle_timeout unless drain_started_at
        left = @policy.drain_timeout - (now - drain_started_at)
        return Math.max(left, SHORTEST_WATCHDOG_PAUSE) if left > Time::Span.zero
        begin_closing("drain timeout", is_forced: true)
        return CLOSE_GRACE_PERIOD
      end
      wait = @policy.idle_timeout
      inline_left = nil

      if inline_started_at = @inline_serve_started_at
        if @stream_served_inline
          # The reader has served one stream for too long: reading goes on
          # in a new fiber.
          left = @inline_serve_limit - (now - inline_started_at)
          if left <= Time::Span.zero
            hand_off_reading
          else
            inline_left = left
          end
        end
        # While the reader serves streams itself, look again soon, so the
        # next inline serve need not wake this fiber.
        if @inline_serve_count != @inline_serve_count_seen_by_watchdog
          @inline_serve_count_seen_by_watchdog = @inline_serve_count
          wait = Math.min(wait, @inline_serve_limit)
        end
      end

      unless @has_received_settings
        left = @policy.preface_timeout - (now - @started_at)
        return expire("preface and SETTINGS timeout") if left <= Time::Span.zero
        wait = Math.min(wait, left)
      end

      if (incomplete_since = @incomplete_input_since) && @streams.empty?
        left = @policy.header_timeout - (now - incomplete_since)
        return expire("header completion timeout") if left <= Time::Span.zero
        wait = Math.min(wait, left)
      end

      silent_for = now - @last_received_at
      if @streams.empty?
        left = @policy.idle_timeout - silent_for
        return expire("idle timeout") if left <= Time::Span.zero
        # Never past a PING timeout: a stream that opens meanwhile starts
        # its PING deadline later than this check, so the reader need not
        # wake this fiber for it.
        wait = Math.min(wait, Math.min(left, @policy.ping_timeout))
      elsif ping_sent_at = @liveness_ping_sent_at
        left = @policy.ping_timeout - (now - ping_sent_at)
        return expire("PING timeout") if left <= Time::Span.zero
        wait = Math.min(wait, left)
      else
        left = @policy.ping_timeout - silent_for
        if left <= Time::Span.zero
          @core.ping(LIVENESS_PING_OPAQUE)
          @liveness_ping_sent_at = now
          wait = Math.min(wait, @policy.ping_timeout)
        else
          wait = Math.min(wait, left)
        end
      end

      if drain_started_at = @drain_started_at
        drained_for = now - drain_started_at
        unless @has_sent_final_goaway
          # The drain PING did not return in time: send the final GOAWAY anyway.
          left = @policy.ping_timeout - drained_for
          if left <= Time::Span.zero
            send_final_goaway
          else
            wait = Math.min(wait, left)
          end
        end
        left = @policy.drain_timeout - drained_for
        return expire("drain timeout") if left <= Time::Span.zero
        wait = Math.min(wait, left)
      end

      wait = Math.max(wait, SHORTEST_WATCHDOG_PAUSE)
      # The inline limit is exact: the shortest pause must not stretch it.
      inline_left ? Math.min(wait, inline_left) : wait
    end

    # Closes the connection with GOAWAY NO_ERROR, resetting open streams.
    # Returns how long the watchdog waits before it shuts the socket down,
    # should the client take no more bytes. Runs under the lock.
    private def expire(reason : String) : Time::Span
      Log.debug { "HTTP/2 connection closed: #{reason}" }
      abort_streams_with_goaway
      CLOSE_GRACE_PERIOD
    end
  end
end
