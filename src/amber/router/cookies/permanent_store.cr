require "http/server"
require "./store"

module Amber::Router::Cookies
  class PermanentStore < AbstractStore
    # Returns the form-decoded value stored under the cookie's own name
    # *name*, or `nil` when the cookie is missing.
    def get(name : String) : String?
      if value = @store.get(name)
        URI.decode_www_form(value)
      end
    end

    # Queues a form-encoded value for 400 days regardless of *expires*.
    # The store checks the size
    # of the name and encoded value together before replacing a cookie.
    def set(name : String, value : String, path : String = "/",
            expires : Time? = nil, domain : String? = nil,
            secure : Bool = false, http_only : Bool = false,
            extension : String? = nil,
            samesite : HTTP::Cookie::SameSite? = nil) : Nil
      cookie = HTTP::Cookie.new(name, URI.encode_www_form(value), path, Time.utc + 400.days, domain, secure, http_only,
        samesite: samesite, extension: extension)
      @store[name] = cookie
    end
  end
end
