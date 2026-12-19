module Amber::Router::Cookies
  abstract class AbstractStore
    getter store : Store

    def initialize(@store)
    end

    def [](name)
      get(name)
    end

    def []=(name, value)
      set(name, value)
    end

    # Returns the value decoded by this store or nil when absent.
    abstract def get(name : String) : String?

    abstract def set(name : String, value : String, path : String = "/",
                     expires : Time? = nil, domain : String? = nil,
                     secure : Bool = false, http_only : Bool = false,
                     extension : String? = nil,
                     samesite : HTTP::Cookie::SameSite? = nil)
  end
end
