require "http/server"
require "../../support/*"

module Amber::Router::Cookies
  # Encrypts cookie values. Each value is sealed for its cookie name, so a
  # value set under one name is refused under any other. A value sealed with
  # no name (Amber 2.0.0-beta.21 and earlier) is read while
  # *unbound_values_accepted* is true; see `UnboundValueWindow`.
  class EncryptedStore < AbstractStore
    Log = ::Log.for(self)

    @list_of_names_read_unbound = [] of String

    # Encrypts with *secret* and also decrypts with each of
    # *previous_secrets*; values in the form with no cookie name are read
    # only while *unbound_values_accepted* is true.
    def initialize(@store, secret, previous_secrets : Array(String) = [] of String,
                   @unbound_values_accepted : Bool = UnboundValueWindow.open?)
      @encryptor = Support::MessageEncryptor.new(secret, digest: :sha256, previous_secrets: previous_secrets)
    end

    def get(name)
      if value = @store.get(name)
        verify_and_decrypt(name.to_s, value)
      end
    end

    # Returns `true` when this request read the cookie *name* in the form
    # sealed with no cookie name; setting it again writes the bound form.
    def read_unbound?(name : String) : Bool
      @list_of_names_read_unbound.includes?(name)
    end

    def set(name : String, value : String, path : String = "/", expires : Time? = nil,
            domain : String? = nil, secure : Bool = false,
            http_only : Bool = false, extension : String? = nil,
            samesite : HTTP::Cookie::SameSite? = nil)
      cookie = HTTP::Cookie.new(name, Base64.strict_encode(@encryptor.encrypt(value, purpose: name)),
        path, expires, domain, secure, http_only, extension)
      cookie.samesite = samesite
      raise Exceptions::CookieOverflow.new if cookie.value.bytesize > MAX_COOKIE_SIZE
      @store[name] = cookie
    end

    private def verify_and_decrypt(name : String, encrypted_message : String) : String?
      sealed = Base64.decode(encrypted_message)
      bound_value = @encryptor.decrypt_for(sealed, purpose: name)
      return String.new(bound_value) if bound_value
      return unless @unbound_values_accepted

      unbound_value = String.new(@encryptor.verify_and_decrypt(sealed))
      @list_of_names_read_unbound << name unless read_unbound?(name)
      unbound_value
    rescue e : Exception
      Log.warn { "Failed to decrypt cookie: #{e.message}" }
      nil
    end
  end
end
