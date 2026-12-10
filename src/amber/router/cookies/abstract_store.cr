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

    abstract def get(name)

    # Returns `true` when this request read the cookie *name* in a form that
    # carries no cookie name in its signature (written by Amber 2.0.0-beta.21
    # or earlier). A store that does not sign its values never does.
    def read_unbound?(name : String) : Bool
      false
    end

    abstract def set(name : String, value : String, path : String = "/",
                     expires : Time? = nil, domain : String? = nil,
                     secure : Bool = false, http_only : Bool = false,
                     extension : String? = nil,
                     samesite : HTTP::Cookie::SameSite? = nil)
  end
end
