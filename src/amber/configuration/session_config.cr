require "yaml"

module Amber::Configuration
  class SessionConfig
    include YAML::Serializable

    LIST_OF_VALID_STORES = ["signed_cookie", "encrypted_cookie", "adapter", "redis"]

    # The default `max_age_seconds`: two weeks, the `expires` that generated
    # applications set. Decision record 0009.
    DEFAULT_MAX_AGE_SECONDS = 1_209_600

    # The longest `max_age_seconds` and `expires`: 400 days, the cap browsers
    # put on a cookie's lifetime (RFC 6265bis, sections 5.6.1 and 5.6.2).
    MAX_LIFETIME_SECONDS = 34_560_000

    # How far ahead of this server's clock a session's issue time may be,
    # in seconds: the clock difference allowed between the servers that sign
    # and read a session. A session issued later than that is refused, in
    # every store. Decision record 0009.
    CLOCK_SKEW_SECONDS = 300

    property key : String = "amber.session"

    # Where sessions live. `signed_cookie` (the default) and `encrypted_cookie`
    # keep the session in the visitor's cookie, so the server holds nothing.
    # `adapter` keeps it on the server through `adapter`; `redis` is read the
    # same way.
    property store : String = "signed_cookie"

    # Seconds until the browser drops the session cookie, written as its
    # `Expires` attribute; 0 (the default) writes none, so the cookie ends
    # with the browser session. For `adapter` and `redis` it is also how long
    # an unused session stays on the server. 0 to `MAX_LIFETIME_SECONDS`.
    property expires : Int32 = 0

    # The longest a session lives, in seconds from sign-in (or from its first
    # write), whichever store keeps it. A session older than this is read as
    # empty, so a copied cookie stops working after it, and an adapter session
    # is deleted from the server. 1 to `MAX_LIFETIME_SECONDS`, default
    # `DEFAULT_MAX_AGE_SECONDS`.
    property max_age_seconds : Int32 = DEFAULT_MAX_AGE_SECONDS

    # The session adapter `store: adapter` uses: `memory` or a registered one.
    property adapter : String = "memory"

    # The most sessions the `memory` adapter keeps in one process. When it is
    # full, the session used longest ago is dropped to make room. With
    # `adapter: memory` it is also the most revoked cookie-session ids a
    # process keeps (`Router::Session::RevokedSessionsInProcess`). It is read
    # once, when each is first built.
    property max_memory_sessions : Int32 = Amber::Adapters::MemorySessionAdapter::DEFAULT_MAX_SESSIONS

    def initialize
    end

    def store_type : Symbol
      case @store
      when "signed_cookie"    then :signed_cookie
      when "adapter"          then :adapter
      when "redis"            then :redis
      when "encrypted_cookie" then :encrypted_cookie
      else                         :encrypted_cookie
      end
    end

    # Raises `Amber::Exceptions::ConfigurationError` listing every `session`
    # setting it refuses, so one boot reports them all; a single refusal
    # keeps its own message.
    def validate! : Nil
      list_of_refusals = [] of Amber::Exceptions::ConfigurationError

      unless LIST_OF_VALID_STORES.includes?(@store)
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "session.store must be one of #{LIST_OF_VALID_STORES.join(", ")}, got '#{@store}'"
        )
      end

      unless @expires.in?(0..MAX_LIFETIME_SECONDS)
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "session.expires must be between 0 and #{MAX_LIFETIME_SECONDS} seconds, got #{@expires}"
        )
      end

      unless @max_age_seconds.in?(1..MAX_LIFETIME_SECONDS)
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "session.max_age_seconds must be between 1 and #{MAX_LIFETIME_SECONDS} seconds, got #{@max_age_seconds}"
        )
      end

      if @max_memory_sessions < 1
        list_of_refusals << Amber::Exceptions::ConfigurationError.new(
          "session.max_memory_sessions must be at least 1, got #{@max_memory_sessions}"
        )
      end

      Amber::Exceptions::ConfigurationError.raise_collected(list_of_refusals)
    end
  end
end
