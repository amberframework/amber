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
  # set on its first write and again by `regenerate_id` at sign-in. A session
  # older than *max_age_seconds*, or whose id `destroy` listed in
  # *revoked_sessions*, is read as empty, so a copied cookie stops working
  # at sign-out and when its lifetime ends. A session read from a cookie
  # written before Amber 2.0.0-beta.22 (no cookie name in its signature, no
  # issue time) is read while `Cookies::UnboundValueWindow` is open and is
  # written back in the new form on the same response.
  class CookieStore < AbstractStore
    # The session key that holds when the session was issued.
    ISSUED_AT_KEY = "_issued_at"

    # The session key that holds the id of a session first read in the form
    # written before Amber 2.0.0-beta.22. Copies of that old cookie are read
    # while `Cookies::UnboundValueWindow` is open, so `destroy` keeps this id
    # revoked until the window closes once the session has signed in again
    # (`SIGNED_IN_KEY`).
    OLD_FORM_ID_KEY = "_old_form_id"

    # The session key `regenerate_id` (sign-in) sets. Only a session that
    # holds it is listed as revoked by `destroy`: an anonymous session (a
    # CSRF token, a flash), in either cookie form, holds nothing a copy could
    # misuse, and listing it would let any visitor fill the revoked list for
    # free. A session in the form written before Amber 2.0.0-beta.22 never
    # holds it until it signs in again.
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

    # Gives the session a new id and a new issue time, and keeps its data.
    # Call it (through `HTTP::Server::Context#regenerate_session!`) after
    # sign-in: the session's lifetime starts again from here.
    def regenerate_id : String
      end_websocket_connections
      new_id = UUID.random.to_s
      session["id"] = new_id
      session[ISSUED_AT_KEY] = Time.utc.to_unix.to_s
      session[SIGNED_IN_KEY] = "1"
      new_id
    end

    # Closes the WebSocket connections opened under this session's id; none
    # of them can be recovered, by this visitor or by a copy of their cookie.
    private def end_websocket_connections : Nil
      Amber::WebSockets::ClientSockets.end_connections_of_session(@id_from_request)
      Amber::WebSockets::ClientSockets.end_connections_of_session(session["id"])
    end

    # Lists the id the cookie carried, and the id the session holds now,
    # as revoked until the session's lifetime ends (`max_age_seconds` from
    # its issue time, which may be up to
    # `SessionConfig::CLOCK_SKEW_SECONDS` ahead), when the session was
    # signed in through `regenerate_id`; any other session lists nothing.
    # When the signed-in session was first read in the old cookie form, the
    # id of that old cookie stays revoked until
    # `Cookies::UnboundValueWindow::ACCEPTED_UNTIL` when that is later, so a
    # signed-out copy of the old cookie is never read again.
    private def revoke_session_ids : Nil
      return unless session[SIGNED_IN_KEY]

      now = @read_at
      issued_at = issued_at_unix
      # A session exactly `max_age_seconds` old is still read, so the entry
      # outlives that second by one.
      remaining_seconds = (issued_at ? max_age_seconds - (now.to_unix - issued_at) : max_age_seconds.to_i64) + 1
      longest_seconds = max_age_seconds.to_i64 + Amber::Configuration::SessionConfig::CLOCK_SKEW_SECONDS + 1
      seconds = remaining_seconds.clamp(1_i64, longest_seconds).to_i32
      [@id_from_request, session["id"]].compact.uniq.each do |session_id|
        revoked_sessions.revoke(session_id, seconds, now)
      end

      old_form_id = session[OLD_FORM_ID_KEY]
      return if old_form_id.nil?

      seconds_until_window_closes = (Amber::Router::Cookies::UnboundValueWindow::ACCEPTED_UNTIL - now).total_seconds.ceil.to_i64
      old_form_seconds = Math.max(seconds_until_window_closes, seconds.to_i64).clamp(1_i64, Int32::MAX.to_i64).to_i32
      revoked_sessions.revoke(old_form_id, old_form_seconds, now)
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
        session[ISSUED_AT_KEY] ||= Time.utc.to_unix.to_s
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

    # Replaces a session read from the cookie with an empty one when it
    # cannot be used at *now*: revoked, older than `max_age_seconds`, issued
    # more than `SessionConfig::CLOCK_SKEW_SECONDS` after *now*, or with no
    # issue time in the new cookie form. A session in the form written before
    # Amber 2.0.0-beta.22 must hold an id and no issue time (that form never
    # had one); it is given the issue time *now*, remembers its id in
    # `OLD_FORM_ID_KEY`, and is marked changed so the response writes the
    # new form.
    private def check_read_session(now : Time) : Nil
      return if session.empty?

      read_unbound = store.read_unbound?(key)
      issued_at = issued_at_unix
      now_unix = now.to_unix
      if read_unbound
        return end_read_session unless issued_at.nil? && session["id"]
      else
        return end_read_session if issued_at.nil?
        return end_read_session if issued_at > now_unix + Amber::Configuration::SessionConfig::CLOCK_SKEW_SECONDS
        return end_read_session if now_unix - issued_at > max_age_seconds
      end
      return end_read_session if revoked_sessions.revoked?(session["id"], issued_at, now)
      return unless read_unbound

      session[ISSUED_AT_KEY] = now_unix.to_s
      session[OLD_FORM_ID_KEY] = session["id"]
      session.changed = true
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
  end
end
