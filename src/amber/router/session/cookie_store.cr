module Amber::Router::Session
  class SessionHash
    setter changed = false

    @store : Hash(String, String)
    # The values this session held when it was read from its cookie. Every
    # `Hash` method reaches `@store` through `forward_missing_to`, so a change
    # is found by comparing with this copy, whichever method made it.
    @loaded_values : Hash(String, String)
    forward_missing_to @store

    def initialize(pull : JSON::PullParser)
      @store = Hash(String, String).new(pull)
      @loaded_values = @store.dup
    end

    def initialize
      @store = {} of String => String
      @loaded_values = @store.dup
    end

    # Returns `true` when the session was marked changed or holds different
    # values than its cookie did.
    def changed? : Bool
      @changed || @store != @loaded_values
    end

    @[Deprecated("Use `#changed?`")]
    def changed : Bool
      changed?
    end

    def []=(key : String | Symbol, value)
      if @changed |= (value != @store.fetch(key.to_s, nil))
        if value.nil?
          @store.delete(key.to_s)
        else
          @store[key.to_s] = value.to_s
        end
      end
    end

    # Empties the session and marks it changed, so the response always
    # replaces the cookie the visitor holds.
    def clear
      @changed = true
      @store.clear
      self
    end

    def []?(key : Symbol)
      @store[key.to_s]?
    end

    def [](key)
      @store.fetch(key.to_s, nil)
    end

    def delete(key)
      @changed = true
      @store.delete(key.to_s)
    end
  end

  # The default session store: the whole session lives in the visitor's
  # cookie, signed (`signed_cookie`) or encrypted (`encrypted_cookie`).
  #
  # The session records when it was issued (`ISSUED_AT_KEY`, Unix seconds),
  # set on its first write and again by `regenerate_id` at sign-in, and when
  # it started (`STARTED_AT_KEY`) if that is another second. A session
  # older than *max_age_seconds*, or whose id `destroy` listed in
  # *revoked_sessions*, is read as empty, so a copied cookie stops working
  # at sign-out, when a signed-in session gets a new id (`regenerate_id`),
  # and when its lifetime ends. A cookie written before signed
  # and encrypted values were bound to their cookie name (decision record
  # 0010) reads as no session.
  class CookieStore < AbstractStore
    # The session key that holds when the session was issued: the time the
    # revoked list compares with its cut-off
    # (`RevokedSessionsInProcess#revoked_before`).
    ISSUED_AT_KEY = "_issued_at"

    # The session key that holds the second of the server's clock in which
    # the session started, when it differs from the issue time. The session's
    # age is counted from it, and from the issue time when the key is absent.
    STARTED_AT_KEY = "_started_at"

    # The session key `regenerate_id` (sign-in) sets. Only a session that
    # holds it is listed as revoked by `destroy`: an anonymous session (a
    # CSRF token, a flash) holds nothing a copy could misuse, and listing it
    # would let any visitor fill the revoked list for free.
    SIGNED_IN_KEY = "_signed_in"

    property key : String
    property expires : Int32
    property store : Amber::Router::Cookies::SignedStore | Amber::Router::Cookies::EncryptedStore
    property session : SessionHash
    getter max_age_seconds : Int32
    getter revoked_sessions : RevokedSessionList

    forward_missing_to session

    def self.build(store, settings)
      max_age_seconds = settings[:max_age_seconds]?.try(&.to_i) || Amber::Configuration::SessionConfig::DEFAULT_MAX_AGE_SECONDS
      adapter_name = settings[:adapter]?.try(&.to_s) || "memory"
      new(store, settings[:key].to_s, settings[:expires].to_i,
        max_age_seconds: max_age_seconds,
        revoked_sessions: RevokedSessionList.new(adapter_name))
    end

    getter id_from_request : String?

    # The time the session was read and judged at.
    @read_at : Time

    # *now* is the time the session is judged at; it defaults to the clock.
    def initialize(@store, @key, @expires,
                   @max_age_seconds : Int32 = Amber.settings.session[:max_age_seconds].to_i,
                   @revoked_sessions : RevokedSessionList = RevokedSessionList.new(Amber.settings.session[:adapter].to_s),
                   now : Time = Time.utc)
      @read_at = now
      @session = current_session
      check_read_session(now)
      @id_from_request = @session["id"]
    end

    def id
      session["id"] ||= UUID.random.to_s
    end

    def changed?
      session.changed?
    end

    # Empties the session, its id included, and marks it changed so the
    # empty session replaces the visitor's cookie. When the session was
    # signed in (`regenerate_id`), its ids are listed in `revoked_sessions`
    # for the rest of the session's lifetime, so a copy of the cookie taken
    # before this is read as empty too.
    def destroy
      end_websocket_connections
      revoke_session_ids
      session.clear
    end

    # Gives the session a new id and a new issue time, and keeps its data
    # apart from the CSRF token (`Amber::Pipe::CSRF::CSRF_KEY`), which it
    # drops so the next request that asks for one issues a fresh token: a
    # token handed out before sign-in is refused after it. Call it (through
    # `HTTP::Server::Context#regenerate_session!`) after sign-in: the
    # session's lifetime starts again from here.
    #
    # When the session was signed in already, its earlier ids are listed in
    # `revoked_sessions` for the rest of their lifetime, as `destroy` does,
    # so a copy of the earlier cookie is read as empty from here on and
    # after a later sign-out. An anonymous session's id is not listed.
    #
    # The new times come from `RevokedSessionList#session_start`, so the
    # renewed session stays readable when listing the earlier id overflows
    # the list.
    def regenerate_id : String
      end_websocket_connections
      revoke_session_ids
      new_id = UUID.random.to_s
      session.delete(Amber::Pipe::CSRF::CSRF_KEY)
      session["id"] = new_id
      write_session_start
      session[SIGNED_IN_KEY] = "1"
      new_id
    end

    # Writes when the session starts: its issue time, and the clock's second
    # when that is another one.
    private def write_session_start : Nil
      start = revoked_sessions.session_start
      session[ISSUED_AT_KEY] = start.issued_at.to_s
      session[STARTED_AT_KEY] = start.started_at == start.issued_at ? nil : start.started_at.to_s
    end

    # Closes the WebSocket connections opened under this session's id; none
    # of them can be recovered, by this visitor or by a copy of their cookie.
    private def end_websocket_connections : Nil
      Amber::WebSockets::ClientSockets.end_connections_of_session(@id_from_request)
      Amber::WebSockets::ClientSockets.end_connections_of_session(session["id"])
    end

    # Lists the id the cookie carried, and the id the session holds now,
    # as revoked until the session's lifetime ends (`max_age_seconds` from
    # its start, which may be up to `SessionConfig::CLOCK_SKEW_SECONDS`
    # ahead), when the session was signed in through `regenerate_id`; any
    # other session lists nothing.
    private def revoke_session_ids : Nil
      return unless session[SIGNED_IN_KEY]

      now = @read_at
      issued_at = issued_at_unix
      started_at = started_at_unix
      # A session exactly `max_age_seconds` old is still read, so the entry
      # outlives that second by one.
      remaining_seconds = (started_at ? max_age_seconds - (now.to_unix - started_at) : max_age_seconds.to_i64) + 1
      longest_seconds = max_age_seconds.to_i64 + Amber::Configuration::SessionConfig::CLOCK_SKEW_SECONDS + 1
      seconds = remaining_seconds.clamp(1_i64, longest_seconds).to_i32
      [@id_from_request, session["id"]].compact.uniq.each do |session_id|
        revoked_sessions.revoke(session_id, seconds, now, issued_at)
      end
    end

    def update(hash : Hash(String | Symbol, String))
      hash.each { |key, value| session[key.to_s] = value }
      session
    end

    def set_session
      secure = !Amber.env.development? && !Amber.env.test?
      samesite = HTTP::Cookie::SameSite::Lax

      # A session that holds anything is written with an id and an issue
      # time, so the visitor carries both from the first response that sets
      # the cookie.
      unless session.empty?
        id
        write_session_start unless session[ISSUED_AT_KEY]
      end

      store.set(key, session.to_json,
        expires: expires_at,
        http_only: true,
        secure: secure,
        samesite: samesite)
    end

    def expires_at
      Time.utc + expires.seconds if @expires > 0
    end

    def current_session
      SessionHash.from_json(store[key] || "{}")
    rescue e : JSON::ParseException
      SessionHash.new
    end

    # Reads the session from the cookie as empty when it cannot be used at
    # *now*: revoked, older than `max_age_seconds`, started
    # more than `SessionConfig::CLOCK_SKEW_SECONDS` after *now*, or with no
    # readable issue time or start. A cookie written before signed and
    # encrypted values were bound to their cookie name (decision record 0010)
    # never reaches this check: the store reads it as no cookie at all.
    #
    # An expired session's cookie is replaced by the response. A revoked
    # one's is left alone unless the request writes to the session: a browser
    # can send a request with its earlier cookie beside the one that gives the
    # session a new id, and an empty cookie in that answer would sign it out.
    private def check_read_session(now : Time) : Nil
      return if session.empty?

      issued_at = issued_at_unix
      started_at = started_at_unix
      return end_read_session if issued_at.nil? || started_at.nil?

      now_unix = now.to_unix
      return end_read_session if started_at > now_unix + Amber::Configuration::SessionConfig::CLOCK_SKEW_SECONDS
      return end_read_session if now_unix - started_at > max_age_seconds
      @session = SessionHash.new if revoked_sessions.revoked?(session["id"], issued_at, now)
    end

    # Starts this request with an empty session that replaces the cookie.
    private def end_read_session : Nil
      @session = SessionHash.new.clear
    end

    # When the session was issued, in Unix seconds, or `nil` when it holds
    # no readable issue time.
    private def issued_at_unix : Int64?
      session[ISSUED_AT_KEY].try(&.to_i64?)
    end

    # When the session started, in Unix seconds: the value of
    # `STARTED_AT_KEY`, or the issue time when that key is absent. `nil` when
    # the value cannot be read.
    private def started_at_unix : Int64?
      (session[STARTED_AT_KEY] || session[ISSUED_AT_KEY]).try(&.to_i64?)
    end
  end
end
