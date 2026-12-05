module Amber::HTTP2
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
  # most.
  class DeadlineWatchdog
    # Superseded entries (a due time moved earlier, a connection forgotten)
    # the queue may hold before it is rebuilt from the due times. It also
    # bounds how many closed connections the queue keeps reachable.
    STALE_ENTRY_ALLOWANCE = 64

    # The one watchdog of the process.
    INSTANCE = new

    # One due time in the queue; it is stale once the connection's due time
    # moved (`@due_at_by_connection`).
    private record DueEntry, due_at : Time::Instant, connection : ServeConnection

    @lock = Mutex.new
    @due_at_by_connection = {} of ServeConnection => Time::Instant
    # A binary min-heap on `DueEntry#due_at`.
    @list_of_due_entries = [] of DueEntry
    @is_running = false
    @wakeup = Channel(Nil).new(1)

    # Has *connection* checked at *due_at*, or earlier when it is already
    # due sooner.
    def check_at(connection : ServeConnection, due_at : Time::Instant) : Nil
      @lock.synchronize do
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
          select
          when @wakeup.send(nil)
          else
          end
        end
      end
    end

    # Stops checking *connection*.
    def forget(connection : ServeConnection) : Nil
      @lock.synchronize do
        @due_at_by_connection.delete(connection)
        compact_when_stale
      end
    end

    # Returns how many connections the watchdog checks (for specs).
    def watched_count : Int32
      @lock.synchronize { @due_at_by_connection.size }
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

    # Checks *connection* and queues its next check. A connection whose
    # check raised is no longer watched, as its own watchdog fiber ended
    # before.
    private def check(connection : ServeConnection) : Nil
      pause = connection.check_deadlines_for_watchdog
      check_at(connection, Time.instant + pause) if pause
    rescue error
      Log.error(exception: error) { "HTTP/2 connection watchdog check failed" }
    end

    # Returns the first connection that is due, its due time forgotten, or
    # the pause until the next one; both nil when no connection is left.
    # Runs under the lock.
    private def take_due_connection : {ServeConnection?, Time::Span?}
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

    # Rebuilds the queue from the current due times once it holds more than
    # `STALE_ENTRY_ALLOWANCE` stale entries. Runs under the lock.
    private def compact_when_stale : Nil
      return if @list_of_due_entries.size <= @due_at_by_connection.size + STALE_ENTRY_ALLOWANCE
      @list_of_due_entries.clear
      @due_at_by_connection.each { |connection, due_at| push(DueEntry.new(due_at, connection)) }
    end
  end
end
