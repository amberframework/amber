module Amber::HTTP2
  # :nodoc:
  #
  # Checks the deadlines of every HTTP/2 connection the server serves (see
  # `ServeConnection#check_deadlines_for_watchdog`) from one fiber, in the
  # order they fall due, instead of one sleeping fiber per connection.
  #
  # Each connection has at most one due time. `#check_at` moves it earlier
  # only, so a connection that asks to be checked now (a nearer deadline
  # appeared) is not held back by the later time its last check returned.
  # The fiber starts with the first connection and stops once none is left.
  #
  # A check runs under the connection's lock and never waits on I/O, so one
  # slow connection holds back the others' checks by a lock hand-off at
  # most. A check that raises aborts its connection, which is checked again
  # after `retry_after_failed_check` (by default the grace period a
  # connection closed by force gets), so its socket is still shut down
  # should the client take no more bytes. The retry time replaces the check
  # for now that the abort itself queues, and the fiber yields after a
  # failed check, so a check that keeps raising cannot hold the thread.
  #
  # Besides the connections, it checks `InlineTunnelSweep`, which times the
  # handlers of inline tunnels at work.
  #
  # Lock order: a connection's lock, then the sweep's, then the watchdog's.
  # The watchdog never holds its own lock while it checks a connection.
  class DeadlineWatchdog
    # :nodoc:
    #
    # What the watchdog checks: an HTTP/2 connection (`ServeConnection`), or
    # a stand-in in specs.
    module WatchedConnection
      # Acts on every deadline that has passed and returns how long until
      # the next check, or nil once the connection is over.
      abstract def check_deadlines_for_watchdog : Time::Span?

      # Ends the connection by force; called after its check raised.
      abstract def abort : Nil
    end

    # Superseded entries (a due time moved earlier, a connection forgotten)
    # the queue may hold, at the least, before it is rebuilt from the due
    # times. The queue is rebuilt once its stale entries outnumber both this
    # and the connections watched, so a rebuild, which costs one push per
    # connection, comes at most once per that many stale entries.
    STALE_ENTRY_ALLOWANCE = 64

    # The one watchdog of the process.
    INSTANCE = new

    # One due time in the queue; it is stale once the connection's due time
    # moved (`@due_at_by_connection`).
    private record DueEntry, due_at : Time::Instant, connection : WatchedConnection

    @lock = Mutex.new
    @due_at_by_connection = {} of WatchedConnection => Time::Instant
    # A binary min-heap on `DueEntry#due_at`.
    @list_of_due_entries = [] of DueEntry
    @is_running = false
    @wakeup = Channel(Nil).new(1)
    # The connection the watchdog fiber checks right now, which has no due
    # time meanwhile, and whether `#forget` let go of it during the check:
    # its next due time is then dropped.
    @connection_being_checked : WatchedConnection? = nil
    @was_forgotten_during_check = false

    def initialize(@retry_after_failed_check : Time::Span = ServeConnection::CLOSE_GRACE_PERIOD)
    end

    # Has *connection* checked at *due_at*, or earlier when it is already
    # due sooner.
    def check_at(connection : WatchedConnection, due_at : Time::Instant) : Nil
      @lock.synchronize { queue_check(connection, due_at) }
    end

    # Stops checking *connection*. A check of it that is running now queues
    # no next one. Once no connection is left, the fiber ends now rather
    # than at the due time it sleeps toward.
    def forget(connection : WatchedConnection) : Nil
      @lock.synchronize do
        @due_at_by_connection.delete(connection)
        @was_forgotten_during_check = true if connection.same?(@connection_being_checked)
        compact_when_stale
        wake_fiber if @due_at_by_connection.empty?
      end
    end

    # Returns how many connections the watchdog has a due time for (for
    # specs).
    def watched_count : Int32
      @lock.synchronize { @due_at_by_connection.size }
    end

    # Returns `true` while the watchdog has a due time for *connection* (for
    # specs).
    def watches?(connection : WatchedConnection) : Bool
      @lock.synchronize { @due_at_by_connection.has_key?(connection) }
    end

    # Returns how many entries the queue holds, stale ones included (for
    # specs).
    def queued_entry_count : Int32
      @lock.synchronize { @list_of_due_entries.size }
    end

    # Queues a check of *connection* at *due_at* unless one is due sooner,
    # and starts or wakes the fiber. Runs under the lock.
    private def queue_check(connection : WatchedConnection, due_at : Time::Instant) : Nil
      current_due_at = @due_at_by_connection[connection]?
      return if current_due_at && current_due_at <= due_at
      @due_at_by_connection[connection] = due_at
      is_new_first = @list_of_due_entries.empty? || due_at < @list_of_due_entries.first.due_at
      push(DueEntry.new(due_at, connection))
      compact_when_stale
      if !@is_running
        @is_running = true
        spawn(name: "amber.http2.watchdog") { run }
      elsif is_new_first
        wake_fiber
      end
    end

    # Wakes the fiber from its pause, unless a wakeup already waits for it.
    # Runs under the lock.
    private def wake_fiber : Nil
      select
      when @wakeup.send(nil)
      else
      end
    end

    private def run : Nil
      loop do
        connection = nil
        pause = nil
        @lock.synchronize do
          connection, pause = take_due_connection
          if connection.nil? && pause.nil?
            @is_running = false
            return
          end
          @connection_being_checked = connection
          @was_forgotten_during_check = false
        end
        if connection
          check(connection)
        elsif pause
          select
          when @wakeup.receive
          when timeout(pause)
          end
        end
      end
    end

    # Checks *connection* and queues its next check, unless it was forgotten
    # meanwhile (its teardown ran while the check was finishing). A check
    # that raises aborts the connection, which keeps its deadlines: it is
    # checked again after `@retry_after_failed_check`.
    private def check(connection : WatchedConnection) : Nil
      has_failed = false
      pause = begin
        connection.check_deadlines_for_watchdog
      rescue error
        Log.error(exception: error) { "HTTP/2 connection watchdog check failed: aborting the connection" }
        has_failed = true
        abort_after_failed_check(connection)
        @retry_after_failed_check
      end
      @lock.synchronize do
        is_forgotten = @was_forgotten_during_check
        @connection_being_checked = nil
        @was_forgotten_during_check = false
        if pause && !is_forgotten
          # The abort queued a check for now (closing wakes the watchdog);
          # after a failed check the retry time replaces it, or a check that
          # keeps raising would run again at once, forever.
          @due_at_by_connection.delete(connection) if has_failed
          queue_check(connection, Time.instant + pause)
        end
      end
      # Other fibers (the connection's writer, which tears it down) run
      # before the next check.
      Fiber.yield if has_failed
    end

    private def abort_after_failed_check(connection : WatchedConnection) : Nil
      connection.abort
    rescue error
      Log.error(exception: error) { "HTTP/2 connection abort after a failed watchdog check failed" }
    end

    # Returns the first connection that is due, its due time forgotten, or
    # the pause until the next one; both nil when no connection is left.
    # Runs under the lock.
    private def take_due_connection : {WatchedConnection?, Time::Span?}
      now = Time.instant
      while entry = @list_of_due_entries.first?
        connection = entry.connection
        unless @due_at_by_connection[connection]? == entry.due_at
          pop
          next
        end
        return {nil, entry.due_at - now} if entry.due_at > now
        pop
        @due_at_by_connection.delete(connection)
        return {connection, nil}
      end
      {nil, nil}
    end

    private def push(entry : DueEntry) : Nil
      list_of_entries = @list_of_due_entries
      list_of_entries << entry
      index = list_of_entries.size - 1
      while index > 0
        parent = (index - 1) // 2
        break if list_of_entries[parent].due_at <= list_of_entries[index].due_at
        list_of_entries.swap(parent, index)
        index = parent
      end
    end

    private def pop : Nil
      list_of_entries = @list_of_due_entries
      last = list_of_entries.pop
      return if list_of_entries.empty?
      list_of_entries[0] = last
      index = 0
      size = list_of_entries.size
      loop do
        smallest = index
        left = 2 * index + 1
        right = left + 1
        smallest = left if left < size && list_of_entries[left].due_at < list_of_entries[smallest].due_at
        smallest = right if right < size && list_of_entries[right].due_at < list_of_entries[smallest].due_at
        break if smallest == index
        list_of_entries.swap(smallest, index)
        index = smallest
      end
    end

    # Rebuilds the queue from the current due times once its stale entries
    # (every entry past one per watched connection) outnumber both
    # `STALE_ENTRY_ALLOWANCE` and the connections watched. Runs under the
    # lock.
    private def compact_when_stale : Nil
      live_count = @due_at_by_connection.size
      stale_count = @list_of_due_entries.size - live_count
      return if stale_count <= Math.max(STALE_ENTRY_ALLOWANCE, live_count)
      @list_of_due_entries.clear
      @due_at_by_connection.each { |connection, due_at| push(DueEntry.new(due_at, connection)) }
    end
  end
end
