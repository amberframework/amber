require "./*"
require "http/server"

module Amber::Router::Cookies
  class Store
    include Enumerable(String)

    # The cookie values this request carries, by name, after any change
    # this response made.
    getter cookies : Hash(String, String)
    # The key that signs and encrypts cookies in `#signed` and `#encrypted`.
    getter secret : String
    # The request's host name without its port, or `nil` when there is none:
    # a store made without a host, or a request with no single, well-formed
    # `Host` header.
    property host : String?
    # Whether the request came over HTTPS; a secure cookie is written only
    # when this is `true`.
    property secure : Bool = false

    # Starts an empty store for *host*. *secret* signs and encrypts cookies;
    # *secure* says the request came over HTTPS, so secure cookies are written.
    def initialize(@host : String? = nil, @secret : String = Random::Secure.urlsafe_base64(32), @secure : Bool = false)
      @cookies = {} of String => String
      @set_cookies = {} of String => HTTP::Cookie
      @delete_cookies = {} of String => HTTP::Cookie
    end

    # Reads every cookie in the `Cookie` headers of *headers*, by name; a
    # later cookie with the same name replaces an earlier one.
    def self.from_headers(headers : HTTP::Headers) : Hash(String, HTTP::Cookie)
      cookies = {} of String => HTTP::Cookie
      if values = headers.get?("Cookie")
        values.each do |header|
          HeaderParser.each_cookie(header) do |cookie|
            cookies[cookie.name] = cookie
          end
        end
      end

      cookies
    end

    # Builds the cookie store for *request*, reading its `Cookie` headers and
    # taking the host (without its port) and the HTTPS flag from it. *secret*
    # signs and encrypts cookies; Amber passes `Amber.settings.secret_key_base`.
    def self.build(request : HTTP::Request, secret : String) : Store
      headers = request.headers
      host = request.hostname
      secure = request.https?
      new(host, secret, secure).tap do |store|
        store.update(from_headers(headers))
      end
    end

    # The view of this store that sets cookies expiring 400 days from now (the RFC 6265bis cap).
    def permanent : PermanentStore
      @permanent ||= PermanentStore.new(self)
    end

    # The view of this store that encrypts and signs values with the secret.
    def encrypted : EncryptedStore
      @encrypted ||= EncryptedStore.new(self, @secret, previous_secrets: Amber.settings.previous_secrets)
    end

    # The view of this store that signs values with the secret.
    def signed : SignedStore
      @signed ||= SignedStore.new(self, @secret, previous_secrets: Amber.settings.previous_secrets)
    end

    # Takes each cookie's value from *cookies*, by name, as the request's own.
    def update(cookies : Hash(String, HTTP::Cookie)) : Nil
      cookies.each do |name, cookie|
        @cookies[name] = cookie.value
      end
    end

    # Yields each cookie value.
    def each(& : String -> _) : Nil
      @cookies.values.each do |cookie|
        yield cookie
      end
    end

    # An iterator over the cookie values.
    def each : Iterator(String)
      @cookies.each_value
    end

    # The value of the cookie *name* as stored (still URI-encoded when
    # `#set` wrote it), or `nil` when there is none.
    def [](name : String) : String?
      get(name)
    end

    # Reads the form-decoded value of the cookie *name*, found the way
    # `#delete` finds it (the URI-encoded name `#set` writes when present,
    # else *name* as given), or `nil` when missing. Use this for plain
    # values only. The raw indexer preserves literal plus signs in signed
    # and encrypted cookies.
    def plain_value(name : String) : String?
      if wire_name = resolve_wire_name(name) { |key| @cookies.has_key?(key) }
        URI.decode_www_form(@cookies[wire_name])
      end
    end

    # The value of the cookie *name* as stored (still URI-encoded when
    # `#set` wrote it), or `nil` when there is none.
    def get(name : String) : String?
      @cookies[name]?
    end

    # Sets the cookie *name* to *value* on this response. Both are
    # URI-encoded first. The cookie is checked before anything is queued:
    # `__Secure-` and `__Host-` prefix rules, an encoded name and value of
    # at most `MAX_COOKIE_SIZE` bytes together, `SameSite=None` only with
    # *secure*, and Path, Domain and extension values of at most 1024 bytes;
    # a failed check raises and queues nothing. The cookie is queued for
    # `#write` when its value differs from the request's, when *expires* is
    # given, or when it was already queued.
    def set(name : String, value : String, path : String = "/",
            expires : Time? = nil, domain : String? = nil,
            secure : Bool = false, http_only : Bool = false,
            extension : String? = nil,
            samesite : HTTP::Cookie::SameSite? = nil) : Nil
      name = URI.encode_www_form(name)
      value = URI.encode_www_form(value)

      # Validate even when this value was already present on the request.
      cookie = HTTP::Cookie.new(name, value, path, expires, domain, secure, http_only,
        samesite: samesite, extension: extension)
      validate_response_cookie(cookie)
      queue_cookie(name, cookie) if @cookies[name]? != value || expires || @set_cookies.has_key?(name)
    end

    # Expires the cookie *name* and returns its value, or `nil` when there is
    # none. *name* is the name given to `#set`, which the cookie carries
    # URI-encoded. When the store holds no cookie under the encoded name,
    # *name* is taken as the cookie's own name, so a cookie that the request
    # or a signed or encrypted store named is expired too.
    #
    # Queues an expiration only after validating its response attributes.
    # The size limit is not applied: the name came with the request, and
    # an expiration must stay possible for any cookie the request carried.
    def delete(name : String, path : String = "/", domain : String? = nil) : String?
      wire_name = resolve_wire_name(name) { |key| @cookies.has_key?(key) }
      return unless wire_name

      delete_wire_name(wire_name, path, domain)
    end

    # Returns `true` when this response expires the cookie *name*. The
    # URI-encoded name `#set` writes answers first: it answers `false` while
    # that cookie is on the request or waiting to be set, and `true` while it
    # is waiting to expire. When the store knows nothing under the encoded
    # name, *name* as given answers the same way.
    def deleted?(name : String) : Bool
      wire_name = resolve_wire_name(name) { |key| @cookies.has_key?(key) || @set_cookies.has_key?(key) || @delete_cookies.has_key?(key) }
      !wire_name.nil? && wire_name_deleted?(wire_name)
    end

    # :nodoc:
    # Expires the cookie stored under its own wire name *wire_name* and
    # returns its stored value, or `nil` when absent. Shared by `#delete` and
    # `AbstractStore#delete`.
    def delete_wire_name(wire_name : String, path : String = "/", domain : String? = nil) : String?
      return unless @cookies.has_key?(wire_name)

      expiration = HTTP::Cookie.new(wire_name, "", path, ::Time.unix(0), domain)
      validate_response_cookie(expiration, checks_size: false)
      value = @cookies.delete(wire_name)
      @set_cookies.delete(wire_name)
      @delete_cookies[wire_name] = expiration
      value
    end

    # :nodoc:
    # Returns `true` when this response expires the cookie stored under its
    # own wire name *wire_name*. Shared by `#deleted?` and
    # `AbstractStore#deleted?`.
    def wire_name_deleted?(wire_name : String) : Bool
      @delete_cookies.has_key?(wire_name)
    end

    # :nodoc:
    # Which wire key a cookie table holds for a caller's name.
    enum WireKeyChoice : UInt8
      Encoded
      Literal
      Absent
    end

    # :nodoc:
    # Presence of the URI-encoded and literal wire keys in one cookie table.
    record WireKeyFacts, has_encoded : Bool, has_literal : Bool

    # :nodoc:
    # The facts and precedence rule shared by `#delete`, `#deleted?`,
    # `#plain_value`, and the proof spec: prefer the URI-encoded name `#set`
    # writes when present, fall back to the literal wire name, or report
    # `Absent`.
    WIRE_KEY_RULE = {
      WireKeyFacts.new(has_encoded: false, has_literal: false) => WireKeyChoice::Absent,
      WireKeyFacts.new(has_encoded: false, has_literal: true)  => WireKeyChoice::Literal,
      WireKeyFacts.new(has_encoded: true, has_literal: false)  => WireKeyChoice::Encoded,
      WireKeyFacts.new(has_encoded: true, has_literal: true)   => WireKeyChoice::Encoded,
    }

    # Resolves *name* with `WIRE_KEY_RULE`, returning the URI-encoded wire key
    # when the block holds for it, else *name* when the block holds for it, or
    # `nil` when neither matches.
    private def resolve_wire_name(name : String, & : String -> Bool) : String?
      encoded_name = URI.encode_www_form(name)
      has_encoded = yield encoded_name
      has_literal = encoded_name == name ? has_encoded : yield name
      case WIRE_KEY_RULE[WireKeyFacts.new(has_encoded: has_encoded, has_literal: has_literal)]
      in .encoded? then encoded_name
      in .literal? then name
      in .absent?  then nil
      end
    end

    # Sets the cookie *name* to *value* with the defaults of `#set`.
    def []=(name : String, value : String) : Nil
      set(name, value)
    end

    # Queues a fully encoded cookie after checking the same limits as #set.
    # The store keeps its own copy, so a later change to the caller's cookie
    # cannot bypass those checks before #write. *name* must equal the
    # cookie's own name, byte for byte (cookie names are case-sensitive), so
    # the store answers for the cookie the browser receives; otherwise this
    # raises `ArgumentError` and queues nothing.
    def []=(name : String, cookie : HTTP::Cookie) : Nil
      unless cookie.name == name
        raise ArgumentError.new("Cookie name #{cookie.name.inspect} does not match its store key #{name.inspect}")
      end
      checked_cookie = cookie.dup
      validate_response_cookie(checked_cookie)
      queue_cookie(name, checked_cookie)
    end

    # draft-ietf-httpbis-rfc6265bis-22 section 5.6 step 5: a browser ignores
    # a cookie whose name and value together exceed 4096 octets. Amber
    # measures both as they will be sent, after any encoding, signature or
    # encryption, so it never queues a cookie the browser would drop.
    # *checks_size* is false only for `#delete`'s expiration.
    private def validate_response_cookie(cookie : HTTP::Cookie, checks_size : Bool = true) : Nil
      # RFC 6265bis-22 section 4.1.3: attributes set after construction
      # must still meet the __Secure- and __Host- prefix requirements.
      cookie.validate!
      if checks_size && cookie.name.bytesize.to_u64 + cookie.value.bytesize.to_u64 > MAX_COOKIE_SIZE
        raise Exceptions::CookieOverflow.new(COOKIE_OVERFLOW_MESSAGE)
      end

      # draft-ietf-httpbis-rfc6265bis-22 sections 5.6 and 5.7.
      if cookie.samesite == HTTP::Cookie::SameSite::None && !cookie.secure
        raise ArgumentError.new("SameSite=None requires Secure")
      end
      validate_attribute("Path", cookie.path)
      validate_attribute("Domain", cookie.domain)
      if extension = cookie.extension
        # Section 5.6 measures the value after the first equals sign.
        # A bare flag has an empty value. Keep the original wire spelling.
        extension.split(';') do |attribute|
          value = attribute.partition('=')[2]
          validate_attribute("Extension", value.strip(" \t"))
        end
      end
    end

    private def validate_attribute(attribute : String, value : String?) : Nil
      if value && value.bytesize > 1024_u16
        raise ArgumentError.new("#{attribute} exceeds 1024 bytes")
      end
    end

    private def queue_cookie(name : String, cookie : HTTP::Cookie) : Nil
      @cookies[name] = cookie.value
      @set_cookies[name] = cookie
      @delete_cookies.delete(name)
    end

    # Forgets every cookie waiting to be set or expired, so none of them is
    # written. The error page that answers a failed action calls it: the
    # page carries none of the cookies the action set.
    def discard_waiting : Nil
      @set_cookies.clear
      @delete_cookies.clear
    end

    # Returns `true` when this response has a cookie to set or to expire.
    def has_cookies_to_write? : Bool
      !@set_cookies.empty? || !@delete_cookies.empty?
    end

    # Adds a `Set-Cookie` header for every cookie waiting to be set or
    # expired, once: a cookie written here is no longer waiting, so a second
    # call adds nothing for it.
    def write(headers : HTTP::Headers) : Nil
      return unless has_cookies_to_write?

      cookies = [] of String
      @set_cookies.each { |_, cookie| cookies << cookie.to_set_cookie_header if write_cookie?(cookie) }
      @delete_cookies.each { |_, cookie| cookies << cookie.to_set_cookie_header }
      headers.add("Set-Cookie", cookies)
      @set_cookies.clear
      @delete_cookies.clear
    end

    # Returns `true` when *cookie* may be written on this response: a
    # secure cookie only over HTTPS.
    def write_cookie?(cookie : HTTP::Cookie) : Bool
      @secure || !cookie.secure
    end
  end
end
