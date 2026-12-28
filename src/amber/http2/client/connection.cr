module Amber::HTTP2
  class Client
    # One HTTP/2 connection of a `Client`, which carries many requests at
    # once, one stream each.
    #
    # The protocol state lives in one `Mica::HTTP2::Connection` (role
    # client), which does no I/O. Around it run, as in `ServeConnection`:
    #
    # - the reader fiber: reads the socket and feeds the core, which owns
    #   the HPACK decoder, and hands each stream what arrived for it;
    # - the writer fiber: whenever woken, takes every byte the core has
    #   queued (header blocks the HPACK encoder produced, DATA, WINDOW_UPDATE
    #   credits) and writes it with one flush;
    # - the watchdog fiber: closes the connection once it has been idle for
    #   the idle timeout, and checks a silent server with a PING, failing the
    #   open requests when no acknowledgment arrives within the PING timeout.
    #
    # Each request runs in its caller's fiber: it opens its stream (waiting
    # for a free slot under the server's SETTINGS_MAX_CONCURRENT_STREAMS),
    # sends its body as the flow-control windows allow, then reads the
    # response, crediting each body byte back to the server as it is read.
    #
    # Every touch of the core and the stream table happens under one lock
    # per connection, never held across I/O.
    class Connection
      # Bytes read from the socket at once.
      READ_BUFFER_BYTESIZE = 65_536

      # The opaque data of the PING that checks a silent server is there.
      LIVENESS_PING_OPAQUE = "amberCLI".to_slice

      # The concurrent streams assumed before the server's SETTINGS arrive
      # (RFC 9113 section 6.5.2 recommends servers allow at least 100). A
      # server that allows fewer refuses the rest with REFUSED_STREAM, and
      # the client sends them again once the real limit is known.
      ASSUMED_MAX_CONCURRENT_STREAMS = 100_u32

      # The shortest pause of the watchdog between two checks.
      SHORTEST_WATCHDOG_PAUSE = TimeLimits::SHORTEST_WATCHDOG_PAUSE

      @lock = Mutex.new
      @streams = {} of Int32 => Stream
      @list_of_slot_waiters = [] of Channel(Nil)
      @list_of_streams_waiting_to_send = Set(Stream).new
      @writer_wakeup = Channel(Nil).new(1)
      @watchdog_wakeup = Channel(Nil).new(1)
      @is_going_away = false
      @is_closing = false
      @is_over = false
      @liveness_ping_sent_at : Time::Instant? = nil
      # Set once the server's first SETTINGS frame has arrived.
      @has_received_settings = false

      # *tcp_socket* is the TCP connection under *socket* (the same object
      # in plaintext); closing shuts it down first, which wakes the reader.
      def initialize(@socket : IO, @tcp_socket : TCPSocket, limits : H2::ConnectionLimits, @idle_timeout : Time::Span, @ping_timeout : Time::Span)
        @core = H2::Connection.new(:client, limits)
        @started_at = Time.instant
        @last_received_at = @started_at
        @idle_watch = TimeLimits::IdleWatch.new(@idle_timeout)
        # A write blocked this long on a server that takes no bytes fails,
        # so no fiber waits on such a server forever.
        socket = @socket
        socket.write_timeout = @ping_timeout if socket.responds_to?(:write_timeout=)
      end

      # Starts the reader, writer and watchdog fibers, and sends the
      # connection preface and SETTINGS (ENABLE_PUSH 0).
      def start : Nil
        spawn(name: "amber.http2.client.reader") { run_reader }
        spawn(name: "amber.http2.client.writer") { run_writer }
        spawn(name: "amber.http2.client.watchdog") { run_watchdog }
        wake_writer
      end

      # Whether new requests may open streams here: false once either side
      # sent GOAWAY, or the connection is closing or over.
      def accepting_streams? : Bool
        @lock.synchronize { accepts_streams_now? }
      end

      # Whether the connection has ended.
      def over? : Bool
        @lock.synchronize { @is_over }
      end

      # Opens a stream for a request with *list_of_headers* (with
      # END_STREAM when *ends_stream*, a request without a body), waiting
      # for a free slot as long as *clock* allows. Raises
      # `UnusableConnectionError` when the connection stops taking streams
      # first, or has used its last stream id. A stream that
      # *carries_tunnel* (a WebSocket session) gets its own wakeup for
      # sending, since it has a fiber that receives while another sends.
      def open_stream(list_of_headers : Array(HPACK::Header), ends_stream : Bool, clock : RequestClock,
                      carries_tunnel : Bool = false) : Stream
        deadline = Time.instant + clock.next_wait
        loop do
          stream = nil
          waiter = Channel(Nil).new(1)
          has_outbound_bytes = false
          @lock.synchronize do
            if has_used_every_stream_id?
              # RFC 9113 section 5.1.1: a client out of stream ids opens a
              # new connection. This one finishes its open streams.
              go_away("stream ids used up")
              has_outbound_bytes = true
            end
            unless accepts_streams_now?
              wake_writer if has_outbound_bytes
              raise UnusableConnectionError.new("The HTTP/2 connection takes no new streams")
            end
            if has_free_slot?
              stream = open_stream_now(list_of_headers, ends_stream, carries_tunnel)
            else
              @list_of_slot_waiters << waiter
            end
          end
          if stream
            wake_writer
            return stream
          end
          left = deadline - Time.instant
          select
          when waiter.receive
          when timeout(Math.max(left, Time::Span.zero))
            @lock.synchronize { @list_of_slot_waiters.delete(waiter) }
            raise clock.timeout_error("No HTTP/2 stream became free")
          end
        end
      end

      # Waits, as long as *clock* allows, for the server's first SETTINGS
      # frame, and returns whether it allows extended CONNECT
      # (SETTINGS_ENABLE_CONNECT_PROTOCOL 1, RFC 8441 section 3).
      def allows_extended_connect?(clock : RequestClock) : Bool
        deadline = Time.instant + clock.next_wait
        loop do
          waiter = Channel(Nil).new(1)
          @lock.synchronize do
            return @core.peer_enable_connect_protocol? if @has_received_settings
            raise ConnectionLostError.new("The HTTP/2 connection closed before the server's SETTINGS arrived") unless accepts_streams_now?
            # Every read the reader fiber takes wakes the slot waiters.
            @list_of_slot_waiters << waiter
          end
          left = deadline - Time.instant
          select
          when waiter.receive
          when timeout(Math.max(left, Time::Span.zero))
            @lock.synchronize { @list_of_slot_waiters.delete(waiter) }
            raise clock.timeout_error("The server's HTTP/2 SETTINGS did not arrive")
          end
        end
      end

      # Sends *slice* as DATA on *stream* (with END_STREAM when
      # *ends_stream*), waiting as long as *clock* allows each time the
      # stream or connection window is spent. Returns false when sending
      # should stop and the response that arrived be read instead: the
      # server finished its response and asked the client to stop
      # (RST_STREAM NO_ERROR, RFC 9113 section 8.1), or finished it and the
      # connection is closing. Raises when the stream was reset otherwise or
      # the connection failed.
      def send_data(stream : Stream, slice : Bytes, ends_stream : Bool, clock : RequestClock) : Bool
        remaining = slice
        loop do
          must_wait = false
          @lock.synchronize do
            return false unless check_sendable(stream)
            sent_bytesize = @core.send_data(stream.id, remaining, ends_stream)
            if sent_bytesize < remaining.size
              must_wait = true
              @list_of_streams_waiting_to_send << stream
            end
            remaining += sent_bytesize
          end
          wake_writer
          return true unless must_wait
          unless stream.wait_for_send_wakeup(clock.next_wait)
            raise clock.timeout_error("The server opened no flow-control window on stream #{stream.id}")
          end
        end
      rescue error : H2::ConnectionStateError
        @lock.synchronize { return false unless check_sendable(stream) }
        raise ConnectionLostError.new("HTTP/2 stream #{stream.id} closed while its request body was sent: #{error.message}")
      end

      # Waits for the response's header block on *stream*, as long as
      # *clock* allows: its response head timeout, cut to what is left of
      # its request timeout.
      def wait_for_response(stream : Stream, clock : RequestClock) : Array(HPACK::Header)
        phase = RequestClock::Phase::AwaitingResponseHead
        deadline = Time.instant + clock.next_wait(phase)
        loop do
          @lock.synchronize do
            if list_of_headers = stream.list_of_response_headers
              return list_of_headers
            end
            raise_stream_failure(stream)
          end
          left = deadline - Time.instant
          if left <= Time::Span.zero || !stream.wait_for_wakeup(left)
            raise clock.timeout_error("No HTTP/2 response arrived on stream #{stream.id}", phase)
          end
        end
      end

      # Copies response body bytes of *stream* into *slice* and credits them
      # back to the server: returns the count, 0 at the end of the body, or
      # nil when the caller must wait. Raises when the stream was reset or
      # the connection failed before the body ended, and when the stream was
      # released with body bytes unread, also after the server had ended it.
      def read_body(stream : Stream, slice : Bytes) : Int32?
        count = nil
        has_outbound_bytes = false
        @lock.synchronize do
          facts = stream.read_facts(
            is_connection_over: @is_over,
            bytes_waiting: slice.empty? ? 0_u32 : stream.buffered_bytesize,
          )
          case Stream::BodyReadRule.decide_read(facts)
          in .bytes?
            taken = stream.take_into(slice)
            unless @is_over
              @core.acknowledge_received_data(stream.id, taken)
              has_outbound_bytes = @core.outbound_bytes > 0
            end
            count = taken
          in .clean_end?
            count = 0
          in .wait?
            # No bytes wait yet and the stream is still live.
          in .stream_closed_error?, .connection_lost_error?, .abandoned_error?, .timeout_error?
            raise_stream_failure(stream)
          end
        end
        wake_writer if has_outbound_bytes
        count
      end

      # Called once a request is done with *stream*, whether its response
      # was read to the end or not. A stream still open is reset with
      # CANCEL; body bytes left unread are dropped and credited back to the
      # server. A fiber still reading or sending on it (a request abandoned,
      # or a WebSocket session aborted, from another fiber) wakes and gets
      # `StreamClosedError`; a body that was read whole still ends cleanly.
      #
      # Once the connection is over, a tunnel keeps its unread bytes: a
      # WebSocket whose close could not be sent any more still reads the
      # messages that had arrived.
      # collar: none, internal to a live connection; driven by h2c_client_spec.cr idle examples and TimeLimits::IdleWatch#request_ends in timeouts_proof_spec.cr
      def release(stream : Stream) : Nil
        @lock.synchronize do
          return unless @streams.delete(stream.id)
          @list_of_streams_waiting_to_send.delete(stream)
          # A read or a send waiting in another fiber (a WebSocket session)
          # finds the stream gone at once.
          stream.mark_released
          stream.wake_all
          unread_bytesize = Stream::BodyReadRule.drops_unread_bytes_on_release?(@is_over, stream.carries_tunnel?) ? stream.discard : 0
          unless @is_over
            begin
              if @core.stream_state(stream.id).closed?
                @core.acknowledge_received_data(stream.id, unread_bytesize) if unread_bytesize > 0
              else
                @core.reset_stream(stream.id, ErrorCode::Cancel)
              end
            rescue error : H2::ConnectionStateError
              Log.debug { "HTTP/2 client stream #{stream.id} release: #{error.message}" }
            end
          end
          move = @idle_watch.request_ends(Time.instant - @started_at)
          @idle_watch = move.watch
          # With a stream open the watchdog sleeps toward the PING deadline;
          # from now on the idle deadline applies instead.
          wake_watchdog if move.should_wake_watchdog?
          wake_slot_waiters
          close_when_done
        end
        wake_writer
      end

      # Closes the connection: GOAWAY, then the socket. Open requests fail
      # with `ConnectionLostError`.
      def close : Nil
        @lock.synchronize do
          return if @is_over || @is_closing
          send_goaway
          fail_streams(ConnectionLostError.new("The HTTP/2 client was closed"))
          begin_closing("closed by the client")
        end
        wake_writer
      end

      private def accepts_streams_now? : Bool
        !(@is_going_away || @is_closing || @is_over || @core.closed?)
      end

      # Whether the last stream id a client may use (2^31-1) is taken.
      private def has_used_every_stream_id? : Bool
        @core.highest_local_stream_id >= Int32::MAX - 1
      end

      # Takes no new streams, sends GOAWAY, and closes once the open
      # streams finish. Runs under the lock.
      private def go_away(reason : String) : Nil
        return if @is_going_away
        Log.debug { "HTTP/2 client connection going away: #{reason}" }
        send_goaway
        @is_going_away = true
        wake_slot_waiters
        close_when_done
      end

      private def has_free_slot? : Bool
        allowed = @core.peer_max_concurrent_streams || ASSUMED_MAX_CONCURRENT_STREAMS
        @core.open_stream_count < allowed
      end

      # Runs under the lock.
      # collar: none, private; driven by h2c_client_spec.cr idle examples and TimeLimits::IdleWatch#request_starts in timeouts_proof_spec.cr
      private def open_stream_now(list_of_headers : Array(HPACK::Header), ends_stream : Bool, carries_tunnel : Bool) : Stream
        stream = Stream.new(@core.next_stream_id, carries_tunnel)
        begin
          @core.send_headers(stream.id, list_of_headers, ends_stream)
        rescue error : H2::ConnectionStateError
          raise UnusableConnectionError.new("The HTTP/2 connection refused a new stream: #{error.message}")
        end
        @streams[stream.id] = stream
        move = @idle_watch.request_starts(Time.instant - @started_at)
        @idle_watch = move.watch
        # The last stream id is taken: later requests go to a new connection.
        go_away("stream ids used up") if has_used_every_stream_id?
        # The watchdog sleeps toward the idle deadline; with a stream open
        # the PING deadline applies instead.
        wake_watchdog if move.should_wake_watchdog?
        stream
      end

      # Returns true when *stream* may still send, false when the server
      # finished and asked the client to stop; raises when it cannot finish.
      # Runs under the lock.
      private def check_sendable(stream : Stream) : Bool
        reset_code = stream.reset_code
        return false if reset_code && reset_code.no_error? && stream.list_of_response_headers
        # The response is complete and the connection is ending: the rest of
        # the body could never be sent, and the response stands.
        return false if stream.has_ended? && (@is_over || @is_closing || @core.closed?)
        raise_stream_failure(stream)
        true
      end

      # Raises the error that ended *stream*, if one did. Runs under the
      # lock.
      private def raise_stream_failure(stream : Stream) : Nil
        # A reset comes first: a stream the server refused stays refused
        # (and so safe to send again) when the connection closes after.
        if reset_code = stream.reset_code
          if reset_code.refused_stream?
            # Unprocessed, and so safe to send again, only while no part of
            # the response has arrived.
            unless stream.list_of_response_headers
              raise StreamRefusedError.new(stream.id, reset_code, stream.reset_code_value)
            end
            raise ConnectionLostError.new("The server went away after its response on stream #{stream.id} began")
          end
          raise StreamResetError.new(stream.id, reset_code, stream.reset_code_value)
        end
        if failure = stream.failure
          raise failure
        end
        if stream.was_released?
          raise StreamClosedError.new("HTTP/2 stream #{stream.id} was released by the client")
        end
      end

      # Reads the socket until it ends, feeding each chunk to the core.
      private def run_reader : Nil
        buffer = Bytes.new(READ_BUFFER_BYTESIZE)
        loop do
          count = @socket.read(buffer)
          break if count == 0
          receive(buffer[0, count])
        end
      rescue error : IO::Error
        Log.debug { "HTTP/2 client connection read ended: #{error.message}" }
      ensure
        @lock.synchronize do
          fail_streams(ConnectionLostError.new("The server closed the HTTP/2 connection"))
          begin_closing("reading ended")
        end
        wake_writer
      end

      # Feeds *bytes* to the core and acts on the events it returns.
      private def receive(bytes : Bytes) : Nil
        has_outbound_bytes = false
        @lock.synchronize do
          return if @is_over
          now = Time.instant
          @last_received_at = now
          @liveness_ping_sent_at = nil
          # Abuse windows (resets, control frames) follow the clock.
          @core.tick(now - @started_at)
          @core.receive_data(bytes).each { |event| apply(event) }
          wake_slot_waiters
          has_outbound_bytes = @core.outbound_bytes > 0
        end
        wake_writer if has_outbound_bytes
      end

      # Acts on one event of the core. Runs under the lock.
      private def apply(event : H2::Event) : Nil
        if event.is_a?(H2::ResponseReceived)
          if stream = @streams[event.stream_id]?
            stream.accept_response(event.headers)
            stream.wake
          end
        elsif event.is_a?(H2::DataReceived)
          accept_data(event)
        elsif event.is_a?(H2::TrailersReceived)
          @streams[event.stream_id]?.try &.accept_trailers(event.headers)
        elsif event.is_a?(H2::StreamEnded)
          if stream = @streams[event.stream_id]?
            stream.mark_ended
            stream.wake_all
          end
        elsif event.is_a?(H2::StreamReset)
          if stream = @streams[event.stream_id]?
            @list_of_streams_waiting_to_send.delete(stream)
            stream.mark_reset(event.error_code, event.error_code_value)
            stream.wake_all
          end
        elsif event.is_a?(H2::WindowUpdated)
          if event.stream_id == 0
            wake_streams_waiting_to_send
          elsif stream = @streams[event.stream_id]?
            @list_of_streams_waiting_to_send.delete(stream)
            stream.wake_sender
          end
        elsif event.is_a?(H2::SettingsChanged)
          @has_received_settings = true
          wake_streams_waiting_to_send
        elsif event.is_a?(H2::ConnectionTerminated)
          end_connection(event)
        end
      end

      # Hands DATA to its stream, or credits it back at once when no request
      # reads it any more. Runs under the lock.
      private def accept_data(event : H2::DataReceived) : Nil
        stream = @streams[event.stream_id]?
        if stream && !stream.was_reset?
          # The bytes point into the read buffer, which the next read reuses.
          stream.append(event.data.dup)
          stream.wake
        elsif event.data.size > 0
          @core.acknowledge_received_data(event.stream_id, event.data.size)
        end
      end

      # The server sent GOAWAY, or the core found a connection error. Runs
      # under the lock.
      private def end_connection(event : H2::ConnectionTerminated) : Nil
        if event.remote?
          # Streams above the last stream id were reset as REFUSED_STREAM
          # by the core; the ones below go on. New requests go elsewhere.
          Log.debug { "HTTP/2 client connection: GOAWAY #{event.error_code}, last stream #{event.last_stream_id}" }
          # Even with an error code, the streams at or below the last stream
          # id go on until the server closes (RFC 9113 section 6.8).
          @is_going_away = true
          wake_slot_waiters
          close_when_done
        else
          # The core queued GOAWAY with the code; no stream can finish.
          error = ProtocolError.new("HTTP/2 connection error #{event.error_code}: #{String.new(event.additional_data)}", event.error_code)
          fail_streams(error)
          begin_closing("connection error #{event.error_code}")
        end
      end

      # Fails every open stream with *error*. Runs under the lock.
      private def fail_streams(error : Error) : Nil
        @streams.each_value do |stream|
          stream.fail(error) unless stream.has_ended? || stream.was_reset?
          stream.wake_all
        end
        @list_of_streams_waiting_to_send.clear
        wake_slot_waiters
      end

      # Closes the connection once it takes no new streams and the last
      # request is done. Runs under the lock.
      private def close_when_done : Nil
        return unless @is_going_away && @streams.empty?
        begin_closing("went away")
      end

      # Marks the connection as closing: once woken, the writer sends what
      # is queued, then closes the socket, which ends the reader. Runs under
      # the lock.
      private def begin_closing(reason : String) : Nil
        unless @is_closing
          Log.debug { "HTTP/2 client connection closing: #{reason}" }
          @is_closing = true
        end
        move = @idle_watch.connection_closes
        @idle_watch = move.watch
        wake_slot_waiters
        wake_watchdog
      end

      # Queues GOAWAY NO_ERROR (the client accepts no streams from the
      # server). Runs under the lock.
      private def send_goaway : Nil
        @core.close(ErrorCode::NoError, 0) unless @core.closed?
      end

      private def wake_slot_waiters : Nil
        return if @list_of_slot_waiters.empty?
        @list_of_slot_waiters.each do |waiter|
          select
          when waiter.send(nil)
          else
          end
        end
        @list_of_slot_waiters.clear
      end

      private def wake_streams_waiting_to_send : Nil
        return if @list_of_streams_waiting_to_send.empty?
        @list_of_streams_waiting_to_send.each(&.wake_sender)
        @list_of_streams_waiting_to_send.clear
      end

      private def wake_writer : Nil
        select
        when @writer_wakeup.send(nil)
        else
        end
      end

      private def wake_watchdog : Nil
        select
        when @watchdog_wakeup.send(nil)
        else
        end
      end

      # Writes what the core queues whenever woken, until the connection
      # closes; then closes the socket.
      private def run_writer : Nil
        loop do
          @writer_wakeup.receive
          write_outbound
          break if @lock.synchronize { @is_closing }
        end
        write_outbound
      rescue error : IO::Error
        Log.debug { "HTTP/2 client connection write ended: #{error.message}" }
      ensure
        @lock.synchronize do
          @is_over = true
          @idle_watch = @idle_watch.connection_closes.watch
          fail_streams(ConnectionLostError.new("The HTTP/2 connection closed"))
        end
        wake_watchdog
        close_socket
      end

      # Writes and flushes what the core has queued, until nothing is left.
      # Only the writer fiber writes, so the socket needs no write lock.
      private def write_outbound : Nil
        loop do
          outbound = @lock.synchronize do
            # The bytes leave the core's queue, so senders waiting for room
            # in it may queue more.
            queued = @core.data_to_send
            wake_streams_waiting_to_send unless queued.empty?
            queued
          end
          break if outbound.empty?
          @socket.write(outbound)
          @socket.flush
        end
      end

      private def close_socket : Nil
        Client.shut_down_reading(@tcp_socket)
        @socket.close
      rescue error : IO::Error
        Log.debug { "HTTP/2 client connection close: #{error.message}" }
      end

      # Checks the idle and PING deadlines, sleeping until the next one in
      # between.
      private def run_watchdog : Nil
        loop do
          pause = @lock.synchronize { check_deadlines }
          wake_writer
          break unless pause
          select
          when @watchdog_wakeup.receive
          when timeout(pause)
          end
        end
      end

      # Acts on every deadline that has passed and returns how long to wait
      # for the next one, or nil once the connection is closing. Runs under
      # the lock.
      private def check_deadlines : Time::Span?
        now = Time.instant
        @idle_watch, decision = @idle_watch.check_at(now - @started_at)
        case decision.action
        in .stop?
          return nil
        in .close_idle?
          send_goaway
          @is_going_away = true
          begin_closing("idle timeout")
          return nil
        in .wait_idle?
          return decision.pause
        in .wait_for_requests?
          # Requests are open; fall through to the PING deadline check.
        end
        if ping_sent_at = @liveness_ping_sent_at
          left = @ping_timeout - (now - ping_sent_at)
          if left <= Time::Span.zero
            send_goaway
            fail_streams(TimeoutError.new("The server did not acknowledge a PING within #{@ping_timeout}"))
            begin_closing("PING timeout")
            return nil
          end
          return Math.max(left, SHORTEST_WATCHDOG_PAUSE)
        end
        left = @ping_timeout - (now - @last_received_at)
        if left <= Time::Span.zero
          @core.ping(LIVENESS_PING_OPAQUE)
          @liveness_ping_sent_at = now
          return @ping_timeout
        end
        Math.max(left, SHORTEST_WATCHDOG_PAUSE)
      end
    end
  end
end
