module Amber::Router::Session
  # The ids of cookie sessions ended by `CookieStore#destroy` (sign-out)
  # before their lifetime ran out. A cookie session keeps everything in the
  # visitor's cookie, so a copy of the cookie would otherwise outlive the
  # sign-out; `CookieStore` reads a session listed here as empty.
  #
  # With the default `memory` adapter the list lives in this process, in a
  # `RevokedSessionsInProcess` of its own that no other entry can push out;
  # when it is full it refuses every session issued up to that moment
  # instead of forgetting a sign-out. An app that runs more than one process
  # uses a shared adapter (such as Redis), which must keep each entry for
  # the time to live it is given. Decision record 0009.
  class RevokedSessionList
    private ENTRY_PREFIX = "amber.revoked_session:"
    private ENTRY_FIELD  = "revoked"

    @adapter : Amber::Adapters::SessionAdapter?

    # *adapter_name* is the `session.adapter` to keep the list in. For
    # `memory` the list is *revoked_in_process*; any other adapter is built
    # the first time the list is read or written.
    def initialize(@adapter_name : String,
                   @revoked_in_process : RevokedSessionsInProcess = RevokedSessionsInProcess.shared)
    end

    # Lists *session_id* as revoked for *seconds* (at least 1) from *now*.
    def revoke(session_id : String, seconds : Int32, now : Time = Time.utc) : Nil
      seconds = Math.max(seconds, 1)
      return @revoked_in_process.revoke(session_id, seconds, now) if in_process?

      adapter.batch(entry_id_of(session_id)) do |operations|
        operations.set(ENTRY_FIELD, "1")
        operations.expire(seconds)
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
  # sign-out: it records the moment in `revoked_before`, empties the list,
  # and from then on every session issued at or before that moment, or with
  # no issue time, is refused. Decision record 0009.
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

    @expiry_of_session_id = {} of String => Int64
    @revoked_before : Int64?
    @mutex = Mutex.new

    def initialize(@capacity : Int32)
    end

    # Unix seconds at or before which every session is refused, or `nil`
    # while the list has never been full.
    def revoked_before : Int64?
      @mutex.synchronize { @revoked_before }
    end

    # The number of ids held now.
    def size : Int32
      @mutex.synchronize { @expiry_of_session_id.size }
    end

    # Lists *session_id* as revoked for *seconds* from *now*.
    def revoke(session_id : String, seconds : Int32, now : Time = Time.utc) : Nil
      now_unix = now.to_unix
      @mutex.synchronize do
        unless @expiry_of_session_id.has_key?(session_id)
          drop_ended_entries(now_unix) if @expiry_of_session_id.size >= @capacity
          if @expiry_of_session_id.size >= @capacity
            # Every session listed, and this one, was issued at or before now.
            @revoked_before = now_unix
            Log.warn do
              "The revoked session list is full (#{@capacity} sign-outs within one session lifetime), " \
              "so every cookie session issued until now is refused; raise session.max_memory_sessions or use a shared session adapter."
            end
            @expiry_of_session_id.clear
            return
          end
        end
        @expiry_of_session_id[session_id] = now_unix + seconds
      end
    end

    # Returns `true` when the session *session_id*, issued at *issued_at*
    # (`nil` when it carries no issue time), must be read as empty at *now*:
    # it is listed and its entry has not ended, or it was issued at or before
    # `revoked_before`.
    def revoked?(session_id : String?, issued_at : Int64?, now : Time = Time.utc) : Bool
      @mutex.synchronize do
        if revoked_before = @revoked_before
          return true if issued_at.nil? || issued_at <= revoked_before
        end
        return false if session_id.nil?

        expiry = @expiry_of_session_id[session_id]?
        !expiry.nil? && now.to_unix < expiry
      end
    end

    private def drop_ended_entries(now_unix : Int64) : Nil
      @expiry_of_session_id.reject! { |_, expiry| expiry <= now_unix }
    end
  end
end
