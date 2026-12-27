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

    # Expires the cookie *name* under its own name and returns the value `#get`
    # returned before expiration, or `nil` when absent or unreadable. Queues an
    # expiration only when the underlying store holds *name*, after checking
    # *path* and *domain*.
    def delete(name : String, path : String = "/", domain : String? = nil) : String?
      value = get(name)
      return unless @store.delete_wire_name(name, path, domain)

      value
    end

    # Returns `true` when this response expires the cookie *name* under its own
    # name.
    def deleted?(name : String) : Bool
      @store.wire_name_deleted?(name)
    end
  end
end
