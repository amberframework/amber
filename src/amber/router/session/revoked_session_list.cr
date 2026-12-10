module Amber::Router::Session
  # The ids of cookie sessions ended by `CookieStore#destroy` (sign-out)
  # before their lifetime ran out. A cookie session keeps everything in the
  # visitor's cookie, so a copy of the cookie would otherwise outlive the
  # sign-out; `CookieStore` reads a session whose id is listed here as empty.
  #
  # The list is kept in the session adapter `session.adapter` names, and
  # each entry lasts only as long as the session could still have lived
  # (`session.max_age_seconds` at most). With the default `memory` adapter
  # it is per process and shares `session.max_memory_sessions` with any
  # adapter sessions; an app that runs more than one process uses a shared
  # adapter (such as Redis) so every process sees each sign-out. Decision
  # record 0009.
  class RevokedSessionList
    private ENTRY_PREFIX = "amber.revoked_session:"
    private ENTRY_FIELD  = "revoked"

    @adapter : Amber::Adapters::SessionAdapter?

    # *adapter_name* is the `session.adapter` to keep the list in. The
    # adapter is built the first time the list is read or written.
    def initialize(@adapter_name : String)
    end

    # Lists *session_id* as revoked for *seconds* (at least 1).
    def revoke(session_id : String, seconds : Int32) : Nil
      entry_id = entry_id_of(session_id)
      adapter.batch(entry_id) do |operations|
        operations.set(ENTRY_FIELD, "1")
        operations.expire(Math.max(seconds, 1))
      end
    end

    # Returns `true` when *session_id* was revoked and its entry has not run
    # out.
    def revoked?(session_id : String) : Bool
      adapter.exists?(entry_id_of(session_id), ENTRY_FIELD)
    end

    private def entry_id_of(session_id : String) : String
      "#{ENTRY_PREFIX}#{session_id}"
    end

    private def adapter : Amber::Adapters::SessionAdapter
      @adapter ||= Amber::Adapters::AdapterFactory.create_session_adapter(@adapter_name)
    end
  end
end
