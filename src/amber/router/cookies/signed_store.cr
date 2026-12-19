require "./*"
require "http/server"
require "../../support/*"

module Amber::Router::Cookies
  # Signs cookie values. Each value is signed for its cookie name, so a
  # value set under one name is refused under any other, and a value signed
  # with no name reads as `nil`.
  class SignedStore < AbstractStore
    Log = ::Log.for(self)

    # Signs with *secret* and also verifies with each of *previous_secrets*.
    def initialize(@store, secret, previous_secrets : Array(String) = [] of String)
      @verifier = Support::MessageVerifier.new(secret, previous_secrets: previous_secrets)
    end

    # Returns the verified value or nil if absent or invalid.
    def get(name : String) : String?
      if value = @store.get(name)
        verify(name.to_s, value)
      end
    end

    def set(name : String, value : String, path : String = "/",
            expires : Time? = nil, domain : String? = nil,
            secure : Bool = false, http_only : Bool = false,
            extension : String? = nil,
            samesite : HTTP::Cookie::SameSite? = nil)
      cookie = HTTP::Cookie.new(name, @verifier.generate(value, purpose: name), path, expires, domain, secure, http_only,
        samesite: samesite, extension: extension)
      @store[name] = cookie
    end

    private def verify(name : String, message : String) : String?
      @verifier.verified(message, purpose: name)
    rescue e : Exception
      Log.warn { "Failed to verify signed cookie: #{e.message}" }
      nil
    end
  end
end
