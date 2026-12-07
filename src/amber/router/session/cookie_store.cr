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

  # This is the default Cookie Store
  class CookieStore < AbstractStore
    property key : String
    property expires : Int32
    property store : Amber::Router::Cookies::SignedStore | Amber::Router::Cookies::EncryptedStore
    property session : SessionHash

    forward_missing_to session

    def self.build(store, settings)
      new(store, settings[:key].to_s, settings[:expires].to_i)
    end

    getter id_from_request : String?

    def initialize(@store, @key, @expires)
      @session = current_session
      @id_from_request = @session["id"]
    end

    def id
      session["id"] ||= UUID.random.to_s
    end

    def changed?
      session.changed?
    end

    # Empties the session, its id included, and marks it changed so the
    # empty session replaces the visitor's cookie.
    def destroy
      forget_connections_to_recover
      session.clear
    end

    # Gives the session a new id and keeps its data. Call it (through
    # `HTTP::Server::Context#regenerate_session!`) after sign-in.
    def regenerate_id : String
      forget_connections_to_recover
      new_id = UUID.random.to_s
      session["id"] = new_id
      new_id
    end

    # A WebSocket connection that disconnected under this session's id can
    # no longer be recovered, by this visitor or by a copy of their cookie.
    private def forget_connections_to_recover : Nil
      Amber::WebSockets::ClientSockets.forget_disconnected_connections_of(@id_from_request)
      Amber::WebSockets::ClientSockets.forget_disconnected_connections_of(session["id"])
    end

    def update(hash : Hash(String | Symbol, String))
      hash.each { |key, value| session[key.to_s] = value }
      session
    end

    def set_session
      secure = !Amber.env.development? && !Amber.env.test?
      samesite = HTTP::Cookie::SameSite::Lax

      # A session that holds anything is written with an id, so the visitor
      # carries one from the first response that sets the cookie.
      id unless session.empty?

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
  end
end
