require "http/server"
require "./store"

module Amber::Router::Cookies
  class PermanentStore < AbstractStore
    def get(name)
      @store.get(name)
    end

    def set(name : String, value : String, path : String = "/",
            expires : Time? = nil, domain : String? = nil,
            secure : Bool = false, http_only : Bool = false,
            extension : String? = nil,
            samesite : HTTP::Cookie::SameSite? = nil)
      cookie = HTTP::Cookie.new(name, value, path, Time.utc + 400.days, domain, secure, http_only,
        samesite: samesite, extension: extension)
      @store[name] = cookie
    end
  end
end
