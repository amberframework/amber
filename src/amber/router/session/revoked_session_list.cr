module Amber::Router::Session
  # When a session starts, in Unix seconds, from one reading of the server's
  # clock. *issued_at* is the time the revoked list compares with its cut-off
  # (`RevokedSessionsInProcess#revoked_before`), and *started_at* is the
  # clock's second, which the session's age is counted from. They differ only
  # while the clock has not passed the cut-off.
  record SessionStart, issued_at : Int64, started_at : Int64

  # The ids of cookie sessions ended before their lifetime ran out, by
  # `CookieStore#destroy` (sign-out) or by `CookieStore#regenerate_id` on a
  # session that was signed in. A cookie session keeps everything in the
  # visitor's cookie, so a copy of the cookie would otherwise outlive that;
  # `CookieStore` reads a session listed here as empty.
  #
  # With the default `memory` adapter the list lives in this process, in a
  # `RevokedSessionsInProcess` of its own that no other entry can push out;
  # when one more id finds it full, it refuses every session issued up to
  # that second instead of forgetting a sign-out. An app that runs more than
  # one process uses a shared adapter (such as Redis), which must keep each
  # entry for the time to live it is given; that time covers the clock skew
  # allowed between servers (`revoke`). Decision records 0009 and 0085.
  class RevokedSessionList
    Log = ::Log.for(self)

    private ENTRY_PREFIX = "amber.revoked_session:"
    private ENTRY_FIELD  = "revoked"

    @adapter : Amber::Adapters::SessionAdapter?

    # *adapter_name* is the `session.adapter` to keep the list in. For
    # `memory` the list is *revoked_in_process*; any other adapter is built
    # the first time the list is read or written.
    def initialize(@adapter_name : String,
                   @revoked_in_process : RevokedSessionsInProcess = RevokedSessionsInProcess.shared)
    end

    # Lists *session_id* as revoked for *seconds* (at least 1) from *now*,
    # this server's clock.
    #
    # In a shared adapter the entry is read by servers whose clocks differ
    # from this one by up to `SessionConfig::CLOCK_SKEW_SECONDS`, so it is
    # kept for *seconds* plus that skew on both sides of this server's
    # clock. When the adapter reports its store's clock
    # (`SessionAdapter#current_time`), the entry is kept until the session's
    # end (*now* + *seconds*) plus the skew by that clock instead, when that
    # is longer, up to one more `CLOCK_SKEW_SECONDS`; a store clock never
    # shortens the entry, and one more than the skew away from this server's
    # clock is logged as a warning.
    #
    # *issued_at* is when the session was issued (Unix seconds, `nil` when
    # it is not known). The list in this process needs it when it is full
    # (`RevokedSessionsInProcess#revoke`); a shared adapter does not use it.
    def revoke(session_id : String, seconds : Int32, now : Time = Time.utc, issued_at : Int64? = nil) : Nil
      seconds = Math.max(seconds, 1)
      return @revoked_in_process.revoke(session_id, seconds, now, issued_at) if in_process?

      shared_seconds = shared_entry_seconds(seconds, now)
      adapter.batch(entry_id_of(session_id)) do |operations|
        operations.set(ENTRY_FIELD, "1")
        operations.expire(shared_seconds)
      end
    end

    # Returns `true` when the session *session_id*, issued at *issued_at*
    # (Unix seconds, `nil` when it carries no issue time), must be read as
    # empty at *now*.
    def revoked?(session_id : String?, issued_at : Int64?, now : Time = Time.utc) : Bool
      return @revoked_in_process.revoked?(session_id, issued_at, now) if in_process?
      return false if session_id.nil?

      adapter.exists?(entry_id_of(session_id), ENTRY_FIELD)
    end

    # The issue time and the start of a session that starts now. With the
    # list in this process the issue time is later than every second the list
    # refuses (`RevokedSessionsInProcess#session_start`); with a shared
    # adapter, which refuses by id only, both are this server's clock.
    def session_start : SessionStart
      return @revoked_in_process.session_start if in_process?

      now_unix = Time.utc.to_unix
      SessionStart.new(issued_at: now_unix, started_at: now_unix)
    end

    # The time to live of a shared entry for a session that ends *seconds*
    # after *now*: the padded form (*seconds* plus the skew on both sides),
    # or longer when the store's clock puts the session's end plus the skew
    # further out, but never past the padded form plus one more skew. That
    # bound is what a store clock within the allowed skew of every server
    # can ask for, so a store clock far behind cannot keep entries for years;
    # never past `Int32::MAX` either.
    private def shared_entry_seconds(seconds : Int32, now : Time) : Int32
      skew = Amber::Configuration::SessionConfig::CLOCK_SKEW_SECONDS.to_i64
      padded_seconds = seconds.to_i64 + 2 * skew
      store_now = adapter.current_time
      return Math.min(padded_seconds, Int32::MAX.to_i64).to_i32 if store_now.nil?

      store_clock_offset = store_now.to_unix - now.to_unix
      if store_clock_offset.abs > skew
        Log.warn do
          "The session store's clock is #{store_clock_offset} s from this server's; " \
          "keep every server and the store within #{skew} s of each other."
        end
      end
      seconds_by_store_clock = seconds.to_i64 + skew - store_clock_offset
      Math.min(seconds_by_store_clock.clamp(padded_seconds, padded_seconds + skew), Int32::MAX.to_i64).to_i32
    end

    private def in_process? : Bool
      @adapter_name == "memory"
    end

    private def entry_id_of(session_id : String) : String
      "#{ENTRY_PREFIX}#{session_id}"
    end

    private def adapter : Amber::Adapters::SessionAdapter
      @adapter ||= Amber::Adapters::AdapterFactory.create_session_adapter(@adapter_name)
    end
  end

  # The revoked cookie-session ids of this process, each with the moment it
  # stops being needed. It holds at most *capacity* ids. Revoking one more
  # when it is full (after dropping the entries that ended) never forgets a
  # sign-out: it records the second in which that happens in
  # `revoked_before`, empties the list, and from then on every session issued
  # at or before `revoked_before`, or with no issue time, is refused. The
  # clock is read under the lock that guards the list, and `revoked_before`
  # only moves forward. Decision records 0009 and 0085.
  #
  # Issue times are whole seconds, so a session issued in the second of the
  # overflow may be one the emptied list held: it is refused. A session that
  # starts after the overflow gets a later issue time (`session_start`), so it
  # is read even when it starts in that same second.
  #
  # An entry ends when the clock reaches its end. The clock that ended it may
  # have run ahead and be corrected later, so the list remembers the latest
  # end and the latest issue time among the entries it dropped. `revoke`,
  # `revoked?` and `session_start` each read the clock under the lock. The
  # first one to find it before that end raises `revoked_before` to that issue
  # time, so every dropped session stays refused. Sessions issued up to that
  # second are refused with them.
  class RevokedSessionsInProcess
    Log = ::Log.for(self)

    @@shared : RevokedSessionsInProcess?
    @@shared_mutex = Mutex.new

    # The list `RevokedSessionList` uses for the `memory` adapter, sized by
    # `session.max_memory_sessions` when it is first used.
    def self.shared : RevokedSessionsInProcess
      @@shared_mutex.synchronize do
        @@shared ||= new(Amber.settings.session_v2.max_memory_sessions)
      end
    end

    # The most ids held at once.
    getter capacity : Int32

    # One revoked session: the second in which its entry ends, and the second
    # in which it was issued. Several dropped entries are remembered as one.
    private record Entry, ends_at : Int64, issued_at : Int64 do
      # The later end and the later issue time of this entry and *other*.
      def latest_with(other : Entry?) : Entry
        return self if other.nil?

        Entry.new(ends_at: Math.max(ends_at, other.ends_at), issued_at: Math.max(issued_at, other.issued_at))
      end
    end

    @entry_of_session_id = {} of String => Entry
    # The latest end and the latest issue time among the entries dropped since
    # `revoked_before` last covered them, or `nil` when there are none.
    @latest_of_dropped : Entry?
    @revoked_before : Int64?
    # The latest issue time of any session revoked here. It can be ahead of
    # the clock: after the clock stepped backward, or when `session_start`
    # gave a session a second later than the clock's.
    @latest_issued_at : Int64 = 0_i64
    @mutex = Mutex.new

    # Holds at most *capacity* revoked ids at once.
    def initialize(@capacity : Int32)
    end

    # Unix seconds at or before which every session is refused, or `nil`
    # while the list has never had to refuse sessions it does not hold: the
    # second of the latest overflow, or a later one when a session revoked here
    # was issued later than that. It also rises to the latest issue time among
    # the dropped entries when the clock is found to be before their latest
    # end. It never moves backward. Reading it does not read the clock.
    def revoked_before : Int64?
      @mutex.synchronize { @revoked_before }
    end

    # The number of ids held now.
    def size : Int32
      @mutex.synchronize { @entry_of_session_id.size }
    end

    # Lists *session_id*, issued at *issued_at* (Unix seconds, `nil` when it
    # is not known), as revoked for *seconds* from *now*. An id that is listed
    # already keeps the later of its two ends.
    #
    # An unknown issue time counts as the second in which the entry ends, the
    # latest it can be by the clock that *now* comes from. A correction after
    # such an entry was dropped then refuses every session issued up to its end.
    #
    # *now* is the time *seconds* is counted from, which may be earlier than
    # the clock: a cookie store passes the time it read the session. A full
    # list drops the entries that ended by *now* and remembers their latest end
    # and issue time; when it is still full, `revoked_before` rises to the
    # clock itself.
    def revoke(session_id : String, seconds : Int32, now : Time = Time.utc, issued_at : Int64? = nil) : Nil
      now_unix = now.to_unix
      ends_at = now_unix + seconds
      entry = Entry.new(ends_at: ends_at, issued_at: issued_at || ends_at)
      @mutex.synchronize do
        clock_unix = current_time.to_unix
        refuse_dropped_sessions(clock_unix)
        @latest_issued_at = Math.max(@latest_issued_at, issued_at) if issued_at
        unless @entry_of_session_id.has_key?(session_id)
          drop_ended_entries(now_unix) if @entry_of_session_id.size >= @capacity
          if @entry_of_session_id.size >= @capacity
            # No listed session, nor this one, has a known issue time after this.
            raise_revoked_before(Math.max(clock_unix, @latest_issued_at))
            Log.warn do
              "The revoked session list is full (#{@capacity} ended sessions within one session lifetime), " \
              "so every cookie session issued until now is refused; raise session.max_memory_sessions or use a shared session adapter."
            end
            @entry_of_session_id.clear
            return
          end
        end
        @entry_of_session_id[session_id] = entry.latest_with(@entry_of_session_id[session_id]?)
      end
    end

    # Returns `true` when the session *session_id*, issued at *issued_at*
    # (`nil` when it carries no issue time), must be read as empty at *now*:
    # it is listed and its entry has not ended, or it was issued at or before
    # `revoked_before`. The clock is read first, so a session whose entry was
    # dropped while the clock ran ahead is refused once the clock is corrected.
    def revoked?(session_id : String?, issued_at : Int64?, now : Time = Time.utc) : Bool
      @mutex.synchronize do
        refuse_dropped_sessions(current_time.to_unix)
        if revoked_before = @revoked_before
          return true if issued_at.nil? || issued_at <= revoked_before
        end
        return false if session_id.nil?

        entry = @entry_of_session_id[session_id]?
        !entry.nil? && now.to_unix < entry.ends_at
      end
    end

    # The issue time and the start of a session that starts now. The start is
    # the clock's second. The issue time is that second too, or the second
    # after `revoked_before` when the clock has not passed that, so a session
    # that starts after an overflow or a correction of the clock is not
    # refused by it.
    def session_start : SessionStart
      @mutex.synchronize do
        now_unix = current_time.to_unix
        refuse_dropped_sessions(now_unix)
        revoked_before = @revoked_before
        issued_at = revoked_before ? Math.max(now_unix, revoked_before + 1) : now_unix
        SessionStart.new(issued_at: issued_at, started_at: now_unix)
      end
    end

    # The clock `revoke`, `revoked?` and `session_start` read, under the lock.
    # A spec overrides it to step the clock.
    private def current_time : Time
      Time.utc
    end

    private def drop_ended_entries(now_unix : Int64) : Nil
      @entry_of_session_id.reject! do |_, entry|
        next false if now_unix < entry.ends_at

        @latest_of_dropped = entry.latest_with(@latest_of_dropped)
        true
      end
    end

    # Refuses the dropped sessions again when the clock is before the latest
    # end among them, which means that it ran ahead when they were dropped.
    # `revoked_before` covers them from then on, so they need no remembering.
    private def refuse_dropped_sessions(clock_unix : Int64) : Nil
      dropped = @latest_of_dropped
      return if dropped.nil? || clock_unix >= dropped.ends_at

      @latest_of_dropped = nil
      raise_revoked_before(dropped.issued_at)
      Log.warn do
        "The server's clock was corrected backward after the revoked session list dropped ended sessions, " \
        "so every cookie session issued up to the latest of them (Unix second #{dropped.issued_at}) is refused."
      end
    end

    # Moves `revoked_before` forward to *cut_off*, never backward.
    private def raise_revoked_before(cut_off : Int64) : Nil
      @revoked_before = Math.max(cut_off, @revoked_before || cut_off)
    end
  end
end
