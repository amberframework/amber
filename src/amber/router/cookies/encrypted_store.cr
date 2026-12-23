require "http/server"
require "../../support/*"

module Amber::Router::Cookies
  # Encrypts cookie values. Each value is sealed for its cookie name, so a
  # value set under one name is refused under any other, and a value sealed
  # with no name reads as `nil`.
  class EncryptedStore < AbstractStore
    Log = ::Log.for(self)

    # Encrypts with *secret* and also decrypts with each of
    # *previous_secrets*.
    def initialize(@store, secret, previous_secrets : Array(String) = [] of String)
      @encryptor = Support::MessageEncryptor.new(secret, digest: :sha256, previous_secrets: previous_secrets)
    end

    # Returns the verified value or nil if absent or invalid.
    def get(name : String) : String?
      if value = @store.get(name)
        verify_and_decrypt(name.to_s, value)
      end
    end

    def set(name : String, value : String, path : String = "/", expires : Time? = nil,
            domain : String? = nil, secure : Bool = false,
            http_only : Bool = false, extension : String? = nil,
            samesite : HTTP::Cookie::SameSite? = nil)
      cookie = HTTP::Cookie.new(name, Base64.strict_encode(@encryptor.encrypt(value, purpose: name)),
        path, expires, domain, secure, http_only,
        samesite: samesite, extension: extension)
      @store[name] = cookie
    end

    private def verify_and_decrypt(name : String, encrypted_message : String) : String?
      sealed = Base64.decode(encrypted_message)
      if bound_value = @encryptor.decrypt_for(sealed, purpose: name)
        String.new(bound_value)
      end
    rescue e : Exception
      Log.warn { "Failed to decrypt cookie: #{e.message}" }
      nil
    end
  end
end
