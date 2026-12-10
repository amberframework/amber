require "uuid"

module Amber::Router::Session
  # Session store implementation that uses the pluggable adapter system.
  #
  # This replaces the hardcoded Redis/Cookie stores with a flexible adapter-based
  # approach that allows users to implement custom session storage backends.
  #
  # The session adapter handles the low-level storage operations while this class
  # provides the higher-level session management logic including session ID
  # generation, cookie handling, and expiration.
  #
  # The cookie carries the session id and the time the session was issued
  # (set when it is created, and again by `regenerate_id` at sign-in). A
  # session older than *max_age_seconds* is deleted from the server and the
  # visitor starts a new one; the server copy also expires at that moment,
  # whatever `expires` says. A cookie written before Amber 2.0.0-beta.22
  # (no cookie name inside it, no issue time) is read while
  # `Cookies::UnboundValueWindow` is open and written back in the new form
  # on the same response.
  class AdapterSessionStore < AbstractStore
    @id : String?
    @is_changed : Bool = false
    getter adapter : Amber::Adapters::SessionAdapter
    property expires : Int32
    property key : String
    property session_id : String
    property cookies : Amber::Router::Cookies::Store
    getter max_age_seconds : Int32

    # When this session was issued, in Unix seconds.
    getter issued_at : Int64

    def self.build(adapter : Amber::Adapters::SessionAdapter, cookies, session)
      max_age_seconds = session[:max_age_seconds]?.try(&.to_i) || Amber::Configuration::SessionConfig::DEFAULT_MAX_AGE_SECONDS
      new(adapter, cookies, session[:key].to_s, session[:expires].to_i, max_age_seconds: max_age_seconds)
    end

    @session_id_from_request : String?

    # *now* is the time the session is judged at; it defaults to the clock.
    def initialize(@adapter, @cookies, @key, @expires = 120,
                   @max_age_seconds : Int32 = Amber.settings.session[:max_age_seconds].to_i,
                   now : Time = Time.utc)
      @issued_at = now.to_unix
      @session_id_from_request = read_session_id(now)
      @session_id = @session_id_from_request || "#{key}:#{id}"
    end

    def id_from_request : String?
      @session_id_from_request
    end

    # Reads the adapter: a session that was destroyed or given a new id, in
    # this process or any other that shares the adapter, or that expired,
    # holds nothing under the id the cookie carried.
    def id_from_request_live? : Bool
      session_id = @session_id_from_request
      !session_id.nil? && !adapter.empty?(session_id)
    end

    def id
      @id ||= UUID.random.to_s
    end

    def changed?
      @is_changed
    end

    # Deletes the session's data and moves the visitor to a new session id,
    # so the id of a destroyed session (a signed-out one, say) is never
    # the id of a later session.
    def destroy
      @is_changed = true
      end_websocket_connections
      adapter.destroy(session_id)
      move_to_new_session_id
    end

    # The one place a session takes a new id. The new session's lifetime
    # starts now.
    private def move_to_new_session_id : Nil
      @id = UUID.random.to_s
      @session_id = "#{key}:#{@id}"
      @issued_at = Time.utc.to_unix
    end

    # Closes the WebSocket connections opened under this session's id; none
    # of them can be recovered, by this visitor or by a copy of their cookie.
    private def end_websocket_connections : Nil
      Amber::WebSockets::ClientSockets.end_connections_of_session(@session_id_from_request)
      Amber::WebSockets::ClientSockets.end_connections_of_session(@session_id)
    end

    def [](key : String | Symbol)
      adapter.get(session_id, key.to_s)
    end

    def []?(key : String | Symbol)
      adapter.get(session_id, key.to_s)
    end

    # Stores *value* as a String, or deletes *key* when *value* is `nil`, so
    # `session[:user_id] = nil` signs a visitor out: a later
    # `session["user_id"]?` is `nil`, as it is in the cookie store, rather than
    # an empty String that still reads as present.
    def []=(key : String | Symbol, value)
      @is_changed = true
      if value.nil?
        adapter.delete(session_id, key.to_s)
      else
        adapter.set(session_id, key.to_s, value.to_s)
      end
    end

    def has_key?(key : String | Symbol) : Bool
      adapter.exists?(session_id, key.to_s)
    end

    def keys
      adapter.keys(session_id)
    end

    def values
      adapter.values(session_id)
    end

    def to_h
      adapter.to_hash(session_id)
    end

    def update(hash : Hash(String | Symbol, String))
      @is_changed = true
      # Convert symbol keys to strings for consistency
      string_hash = hash.transform_keys(&.to_s)
      adapter.batch_set(session_id, string_hash)
    end

    def delete(key : String | Symbol)
      if has_key?(key.to_s)
        @is_changed = true
        adapter.delete(session_id, key.to_s)
      end
    end

    def fetch(key : String | Symbol, default = nil)
      adapter.get(session_id, key.to_s) || default
    end

    def empty?
      adapter.empty?(session_id)
    end

    # Regenerates the session ID to prevent session fixation attacks.
    # Copies all existing session data to a new session, destroys the old
    # session, and updates the cookie with the new session ID.
    #
    # This should be called after successful authentication or any privilege
    # escalation to ensure the user gets a fresh session ID.
    #
    # Returns the new session ID.
    def regenerate_id : String
      end_websocket_connections
      old_session_id = @session_id
      old_data = adapter.to_hash(old_session_id)

      move_to_new_session_id

      # Copy data to new session
      adapter.batch_set(@session_id, old_data) unless old_data.empty?

      adapter.expire(@session_id, server_seconds_left)

      # Destroy old session
      adapter.destroy(old_session_id)

      # Mark as changed so the new session ID cookie gets written
      @is_changed = true

      @session_id
    end

    # Resets the session's time to live on the server: `expires` seconds
    # from now when it is set (sliding expiration), and never past the end
    # of the session's lifetime (`max_age_seconds` from `issued_at`).
    # With `expires: 0` the time to live set when the session was written
    # (`set_session`, `regenerate_id`) stands, and nothing is sent.
    def touch
      adapter.expire(session_id, server_seconds_left) if @expires > 0
    end

    def set_session
      secure = !Amber.env.development? && !Amber.env.test?
      samesite = HTTP::Cookie::SameSite::Lax

      cookies.encrypted.set(key, "#{@issued_at}#{ISSUED_AT_SEPARATOR}#{session_id}",
        expires: expires_at,
        http_only: true,
        secure: secure,
        samesite: samesite)

      adapter.expire(session_id, server_seconds_left)
    end

    # Seconds the server keeps the session from now: `expires` when it is
    # set, and never past the end of its lifetime; at least 1.
    private def server_seconds_left : Int32
      lifetime_left = max_age_seconds - (Time.utc.to_unix - @issued_at)
      seconds_left = @expires > 0 ? Math.min(lifetime_left, @expires.to_i64) : lifetime_left
      seconds_left.clamp(1_i64, max_age_seconds.to_i64).to_i32
    end

    def expires_at
      (Time.utc + expires.seconds) if @expires > 0
    end

    # The session id the request's cookie carries, or `nil`.
    def current_session
      if cookie_value = cookies.encrypted[key]
        split_cookie_value(cookie_value)[1]
      end
    end

    # Separates the issue time from the session id in the cookie value.
    ISSUED_AT_SEPARATOR = '|'

    # Returns the session id the request's cookie carries when the session
    # can be used at *now*, and `nil` otherwise. A session past its lifetime
    # is deleted from the server; one issued more than
    # `SessionConfig::CLOCK_SKEW_SECONDS` after *now* is refused, and so is a
    # cookie in the form written before Amber 2.0.0-beta.22 that carries an
    # issue time (that form never had one). Sets `@issued_at` from the cookie.
    private def read_session_id(now : Time) : String?
      cookie_value = cookies.encrypted[key]
      return unless cookie_value

      issued_at, session_id = split_cookie_value(cookie_value)
      encrypted_cookies = cookies.encrypted
      read_unbound = encrypted_cookies.is_a?(Amber::Router::Cookies::AbstractStore) && encrypted_cookies.read_unbound?(key)
      if read_unbound
        # A cookie written before the issue time was added: its lifetime
        # starts now, and the response writes the new form.
        return unless issued_at.nil?
        @is_changed = true
      elsif issued_at.nil?
        return
      elsif issued_at > now.to_unix + Amber::Configuration::SessionConfig::CLOCK_SKEW_SECONDS
        return
      elsif now.to_unix - issued_at > max_age_seconds
        adapter.destroy(session_id)
        return
      else
        @issued_at = issued_at
      end
      session_id
    end

    # Splits a cookie value into its issue time (`nil` when it has none, as
    # in a cookie written before Amber 2.0.0-beta.22) and its session id.
    private def split_cookie_value(cookie_value : String) : {Int64?, String}
      issued_at_text, separator, session_id = cookie_value.partition(ISSUED_AT_SEPARATOR)
      issued_at = issued_at_text.to_i64? unless separator.empty?
      return {nil, cookie_value} if issued_at.nil?

      {issued_at, session_id}
    end
  end
end
