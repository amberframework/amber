require "./*"
require "http/server"

module Amber::Router::Cookies
  class Store
    include Enumerable(String)

    getter cookies
    getter secret : String
    property host : String?
    property secure : Bool = false

    def initialize(@host = nil, @secret = Random::Secure.urlsafe_base64(32), @secure = false)
      @cookies = {} of String => String
      @set_cookies = {} of String => HTTP::Cookie
      @delete_cookies = {} of String => HTTP::Cookie
    end

    def self.from_headers(headers)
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

    def permanent
      @permanent ||= PermanentStore.new(self)
    end

    def encrypted
      @encrypted ||= EncryptedStore.new(self, @secret, previous_secrets: Amber.settings.previous_secrets)
    end

    def signed
      @signed ||= SignedStore.new(self, @secret, previous_secrets: Amber.settings.previous_secrets)
    end

    def update(cookies)
      cookies.each do |name, cookie|
        @cookies[name] = cookie.value
      end
    end

    def each(& : T -> _)
      @cookies.values.each do |cookie|
        yield cookie
      end
    end

    def each
      @cookies.each_value
    end

    def [](name)
      get(name)
    end

    def get(name)
      @cookies[name]?
    end

    def set(name : String, value : String, path : String = "/",
            expires : Time? = nil, domain : String? = nil,
            secure : Bool = false, http_only : Bool = false,
            extension : String? = nil,
            samesite : HTTP::Cookie::SameSite? = nil)
      name = URI.encode_www_form(name)
      value = URI.encode_www_form(value)

      # Validate even when this value was already present on the request.
      cookie = HTTP::Cookie.new(name, value, path, expires, domain, secure, http_only,
        samesite: samesite, extension: extension)
      validate_response_cookie(cookie)
      queue_cookie(name, cookie) if @cookies[name]? != value || expires || @set_cookies.has_key?(name)
    end

    # Queues an expiration only after validating its response attributes.
    def delete(name : String, path : String = "/", domain : String? = nil) : String?
      return unless @cookies.has_key?(name)

      expiration = HTTP::Cookie.new(name, "", path, ::Time.unix(0), domain)
      validate_response_cookie(expiration)
      value = @cookies.delete(name)
      @set_cookies.delete(name)
      @delete_cookies[name] = expiration
      value
    end

    def deleted?(name)
      @delete_cookies.has_key?(name)
    end

    def []=(name, value)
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

    # RFC 6265 section 6.1 describes browser capacity. Amber measures the
    # value as it will be sent, including any encoding or signature.
    private def validate_response_cookie(cookie : HTTP::Cookie) : Nil
      # RFC 6265bis-22 section 4.1.3: attributes set after construction
      # must still meet the __Secure- and __Host- prefix requirements.
      cookie.validate!
      if cookie.value.bytesize > MAX_COOKIE_SIZE
        raise Exceptions::CookieOverflow.new("Encoded cookie value exceeds #{MAX_COOKIE_SIZE} bytes")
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
    def write(headers)
      return unless has_cookies_to_write?

      cookies = [] of String
      @set_cookies.each { |_, cookie| cookies << cookie.to_set_cookie_header if write_cookie?(cookie) }
      @delete_cookies.each { |_, cookie| cookies << cookie.to_set_cookie_header }
      headers.add("Set-Cookie", cookies)
      @set_cookies.clear
      @delete_cookies.clear
    end

    def write_cookie?(cookie)
      @secure || !cookie.secure
    end
  end
end
