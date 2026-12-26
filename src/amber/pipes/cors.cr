require "./base"
require "../support/field_list"

module Amber
  module Pipe
    module Headers
      VARY              = "Vary"
      ORIGIN            = "Origin"
      REQUEST_METHOD    = "Access-Control-Request-Method"
      REQUEST_HEADERS   = "Access-Control-Request-Headers"
      ALLOW_EXPOSE      = "Access-Control-Expose-Headers"
      ALLOW_ORIGIN      = "Access-Control-Allow-Origin"
      ALLOW_METHODS     = "Access-Control-Allow-Methods"
      ALLOW_HEADERS     = "Access-Control-Allow-Headers"
      ALLOW_CREDENTIALS = "Access-Control-Allow-Credentials"
      ALLOW_MAX_AGE     = "Access-Control-Max-Age"
    end

    # Answers cross-origin requests as the Fetch standard's CORS protocol
    # describes (https://fetch.spec.whatwg.org/#http-cors-protocol).
    #
    # ```
    # pipeline :api do
    #   plug Amber::Pipe::CORS.new(origins: ["https://app.example"], credentials: true)
    # end
    # ```
    #
    # *origins* lists the origins that may read responses: exact origin
    # strings, `Regex` patterns, `OriginRule` procs, or `"*"` for any origin.
    # A request from a listed origin gets that origin back in
    # `Access-Control-Allow-Origin`, with `Vary: Origin`; under `"*"` the
    # header is `*`. A request from any other origin is answered 403. The
    # origin of a request is its `Origin` header and nothing else.
    #
    # A string is compared with the whole origin, exactly: scheme, host and
    # port, in the lowercase form a browser sends. A `Regex` is a full match
    # too: the pattern must match the origin from its first character to its
    # last, as if written between `\A` and `\z`, so
    # `/https:\/\/[a-z0-9-]+\.app\.example/` allows
    # `https://eu.app.example` and neither `https://eu.app.example.evil.net`
    # nor `https://eu.app.example:8443`.
    #
    # *credentials* adds `Access-Control-Allow-Credentials: true`, which lets
    # the browser send cookies and read the response. It needs listed origins:
    # with `"*"` or `"null"` among them the constructor raises
    # `ArgumentError`, because either would let every site read a signed-in
    # user's responses (any page can make its requests carry `Origin: null`).
    # A `Regex` or an `OriginRule` that accepts every origin is as open as
    # `"*"`, and nothing can check that for you: write patterns that name the
    # hosts you mean.
    #
    # A preflight (`OPTIONS` with `Access-Control-Request-Method`) is answered
    # by the pipe: 200 when the method is one of *methods* or one of the
    # methods the Fetch standard always allows (`GET`, `HEAD`, `POST`), and
    # every header named in `Access-Control-Request-Headers` is one of
    # *headers* (names compare without regard to case); 403 otherwise. A
    # preflight that names no headers is one for a request with none to ask
    # about, and passes on its method alone.
    #
    # The pipe is one object shared by every request through its pipeline, so
    # it keeps nothing about a request on itself.
    class CORS < Base
      alias OriginRule = Proc(String, Bool)
      alias OriginList = Array(String | OriginRule)
      alias OriginType = Array(String | Regex)
      ANY_ORIGIN    = "*"
      FORBIDDEN     = "Forbidden for invalid origins, methods or headers"
      ALLOW_METHODS = %w[POST PUT PATCH DELETE]
      ALLOW_HEADERS = %w[Accept Content-Type]

      # The origin a browser sends for a document with no origin of its own
      # (a sandboxed frame, a `data:` page, some redirects).
      OPAQUE_ORIGIN = "null"

      # Methods a preflight may always name (Fetch: CORS-safelisted methods).
      LIST_OF_SAFELISTED_METHODS = {"GET", "HEAD", "POST"}

      WILDCARD_WITH_CREDENTIALS = "Amber::Pipe::CORS cannot allow credentials for any origin (\"*\"): " \
                                  "list the origins that may send credentials, for example " \
                                  "origins: [\"https://app.example\"]"

      OPAQUE_ORIGIN_WITH_CREDENTIALS = "Amber::Pipe::CORS cannot allow credentials for the origin \"null\": " \
                                       "any page can send it, so list the origins that may send credentials, " \
                                       "for example origins: [\"https://app.example\"]"

      @origins : OriginList
      @headers : Array(String)
      @methods : Array(String)
      @expose_headers : Array(String)?
      # Keeps the existing reader paired with the credentials= setter.
      @credentials : Bool
      getter credentials
      # Seconds a browser may cache a preflight result. A nil value omits
      # Access-Control-Max-Age. The maximum is one day.
      getter max_age : UInt32?

      # Accepts signed configuration values and the unsigned age returned by the getter.
      # Raises ArgumentError for a negative duration or more than one day.
      def max_age=(seconds : (Int32 | UInt32)?) : UInt32?
        @max_age = checked_max_age(seconds)
      end

      private def checked_max_age(seconds : (Int32 | UInt32)?) : UInt32?
        return unless seconds
        unless 0 <= seconds <= 86_400
          raise ArgumentError.new("max_age must be in 0..86400, got #{seconds}")
        end
        seconds.to_u32
      end

      # Lists origins as strings, `OriginRule` procs or `Regex` patterns, in
      # any `Array`. The conversion of a `Regex` compiles only in an app that
      # passes one, so an app that lists plain origins links no regex engine.
      def self.new(
        origins : Array = OriginList{ANY_ORIGIN},
        methods : Array(String) = ALLOW_METHODS,
        headers : Array(String) = ALLOW_HEADERS,
        credentials : Bool = false,
        max_age : (Int32 | UInt32)? = 0,
        expose_headers : Array(String)? = nil,
        vary : String? = nil,
      ) : self
        new(
          origin_rules: origin_rules_from(origins),
          allowed_methods: methods,
          allowed_headers: headers,
          allows_credentials: credentials,
          preflight_max_age: max_age,
          exposed_headers: expose_headers,
          also_varies_on: vary,
        )
      end

      protected def initialize(
        *,
        origin_rules @origins : OriginList,
        allowed_methods list_of_methods : Array(String),
        allowed_headers list_of_headers : Array(String),
        allows_credentials @credentials : Bool,
        preflight_max_age : (Int32 | UInt32)?,
        exposed_headers list_of_exposed_headers : Array(String)?,
        also_varies_on @vary : String?,
      )
        # The pipe's own copies, so that a change to a given array, a default
        # constant included, stays outside the pipe.
        @methods = list_of_methods.dup
        @headers = list_of_headers.dup
        @expose_headers = list_of_exposed_headers.dup
        @max_age = checked_max_age(preflight_max_age)
        check_credentials_have_listed_origins(@credentials, @origins)
      end

      # A copy of the allowed origins: adding to it or removing from it leaves
      # the pipe as it is. To change them, assign the whole list with
      # `origins=`, for example `cors.origins = cors.origins << origin`.
      def origins : OriginList
        @origins.dup
      end

      # Replaces the allowed origins with the entries of *origins* and returns a
      # copy of the new list; a later change to either array leaves the pipe as
      # it is. Raises `ArgumentError` for `"*"` or `"null"` while credentials
      # are allowed, and keeps the earlier origins.
      def origins=(origins : Array) : OriginList
        origin_rules = self.class.origin_rules_from(origins)
        check_credentials_have_listed_origins(@credentials, origin_rules)
        @origins = origin_rules
        origin_rules.dup
      end

      # A copy of the methods a preflight may name beside the safelisted ones.
      # To change them, assign the whole list with `methods=`, for example
      # `cors.methods = cors.methods << method`.
      def methods : Array(String)
        @methods.dup
      end

      # Replaces the allowed methods with a copy of *methods* and returns
      # another copy.
      def methods=(methods : Array(String)) : Array(String)
        @methods = methods.dup
        methods.dup
      end

      # A copy of the header names a preflight may name. To change them,
      # assign the whole list with `headers=`, for example
      # `cors.headers = cors.headers << name`.
      def headers : Array(String)
        @headers.dup
      end

      # Replaces the allowed header names with a copy of *headers* and returns
      # another copy.
      def headers=(headers : Array(String)) : Array(String)
        @headers = headers.dup
        headers.dup
      end

      # Turns credentials on or off. Raises `ArgumentError` when turned on
      # while `"*"` or `"null"` is among the origins, and leaves them off.
      def credentials=(credentials : Bool) : Bool
        check_credentials_have_listed_origins(credentials, @origins)
        @credentials = credentials
      end

      # :nodoc:
      def self.origin_rules_from(origins : Array) : OriginList
        origin_rules = OriginList.new(origins.size)
        origins.each { |origin| origin_rules << origin_rule_from(origin) }
        origin_rules
      end

      private def self.origin_rule_from(origin : String | OriginRule) : String | OriginRule
        origin
      end

      # A pattern allows an origin only by matching all of it. The pattern is
      # wrapped once, here, so `/app\.example/` cannot allow
      # `https://app.example.evil.net` by matching a part of it.
      private def self.origin_rule_from(origin : Regex) : String | OriginRule
        whole_origin = Regex.new("\\A(?:#{origin.source})\\z", origin.options)
        OriginRule.new { |request_origin| whole_origin.matches?(request_origin) }
      end

      def call(context : HTTP::Server::Context)
        origin = Origin.new(@origins)
        request_origin = origin.of(context.request)
        vary_on_origin(context.response) unless origin.any_origin?
        return call_next(context) unless request_origin
        return forbidden(context) unless origin.allows?(request_origin)

        if Preflight.preflight?(context.request)
          return forbidden(context) unless allows_preflight?(context.request)

          put_response_headers(context.response, origin, request_origin)
          Preflight.put_preflight_headers(context.request, context.response, max_age)
        else
          put_response_headers(context.response, origin, request_origin)
          call_next(context)
        end
      end

      # Answers 403 and leaves the response's other headers (those the
      # `SecurityHeaders` pipe wrote, for one) as they are.
      def forbidden(context)
        response = context.response
        response.status = HTTP::Status::FORBIDDEN
        response.headers["Content-Type"] = "text/plain"
        response.print("403 Forbidden\n")
      end

      # Reads the pipe's own lists: the public readers copy.
      private def allows_preflight?(request : HTTP::Request) : Bool
        Preflight.valid_method?(request, @methods) && Preflight.valid_headers?(request, @headers)
      end

      private def put_response_headers(response, origin : Origin, request_origin : String) : Nil
        if expose_headers = @expose_headers
          response.headers[Headers::ALLOW_EXPOSE] = expose_headers.join(",")
        end
        if origin.any_origin?
          # Never with credentials: the constructor and the setters refuse
          # the pair, and this stays true if a later change lets it through.
          response.headers[Headers::ALLOW_ORIGIN] = ANY_ORIGIN
        else
          response.headers[Headers::ALLOW_ORIGIN] = request_origin
          response.headers[Headers::ALLOW_CREDENTIALS] = "true" if @credentials
        end
      end

      # Adds `Origin` (and the *vary* option) to `Vary`, keeping what another
      # pipe put there. Every response through a pipe with listed origins
      # varies on `Origin`, the answer to a request without one included, so
      # a cache never serves one origin's answer to another.
      private def vary_on_origin(response) : Nil
        add_to_vary(response, Headers::ORIGIN)
        if vary = @vary
          add_to_vary(response, vary)
        end
      end

      private def add_to_vary(response, field : String) : Nil
        list_of_present = response.headers.get?(Headers::VARY)
        if list_of_present.nil? || list_of_present.empty?
          response.headers[Headers::VARY] = field
          return
        end
        is_present = list_of_present.any? do |value|
          value.split(',').any? { |present| present.strip.compare(field, case_insensitive: true) == 0 }
        end
        return if is_present

        if list_of_present.size == 1
          response.headers[Headers::VARY] = "#{list_of_present.first},#{field}"
        else
          response.headers.add(Headers::VARY, field)
        end
      end

      private def check_credentials_have_listed_origins(credentials : Bool, origins : OriginList) : Nil
        return unless credentials
        raise ArgumentError.new(WILDCARD_WITH_CREDENTIALS) if origins.includes?(ANY_ORIGIN)
        raise ArgumentError.new(OPAQUE_ORIGIN_WITH_CREDENTIALS) if origins.includes?(OPAQUE_ORIGIN)
      end
    end

    module Preflight
      extend self

      # A preflight is an `OPTIONS` request that names the method the browser
      # is about to send. Any other `OPTIONS` is an ordinary request.
      def preflight?(request) : Bool
        request.method == "OPTIONS" && request.headers.has_key?(Headers::REQUEST_METHOD)
      end

      def valid?(context, cors)
        valid_method?(context.request, cors.methods) &&
          valid_headers?(context.request, cors.headers)
      end

      # Answers a valid preflight with the method and the headers it asked
      # about; one that named no headers gets no `Access-Control-Allow-Headers`.
      def put_preflight_headers(request, response, max_age)
        response.headers[Headers::ALLOW_METHODS] = request.headers[Headers::REQUEST_METHOD]
        if requested_headers = request.headers[Headers::REQUEST_HEADERS]?
          response.headers[Headers::ALLOW_HEADERS] = requested_headers
        end
        response.headers[Headers::ALLOW_MAX_AGE] = max_age.to_s if max_age
        response.content_length = 0
        response.flush
      end

      # Whether the method the preflight names is one of *methods* or one the
      # Fetch standard allows without being listed. Method names are case
      # sensitive.
      def valid_method?(request, methods)
        requested_method = request.headers[Headers::REQUEST_METHOD]?
        return false unless requested_method

        methods.includes?(requested_method) || CORS::LIST_OF_SAFELISTED_METHODS.includes?(requested_method)
      end

      # Whether every header the preflight names is one of *headers*. The
      # field is a list (`1#field-name`), read by `Amber::Support::FieldList`
      # (RFC 9110, section 5.6.1): the optional whitespace around each name
      # is not part of it, empty list elements are skipped, and names compare
      # without regard to case. A browser leaves
      # `Access-Control-Request-Headers` out when the request has no header
      # to ask about, so its absence is valid; a header that is present and
      # names nothing, or names something that is not a field name (a
      # token), is malformed.
      # collar: none, called by CORS#call for each preflight; cors_fetch_protocol_spec.cr drives it through the pipe (the empty-element and non-token boundary contexts)
      def valid_headers?(request : HTTP::Request, headers : Array(String)) : Bool
        request_headers = request.headers[Headers::REQUEST_HEADERS]?
        return true if request_headers.nil?

        names_a_header = false
        is_well_formed = Amber::Support::FieldList.each_element(request_headers) do |requested|
          return false unless Amber::Support::FieldList.token?(requested)
          return false unless headers.any? { |allowed| Amber::Support::FieldList.same_token?(requested, allowed) }
          names_a_header = true
        end
        is_well_formed && names_a_header
      end
    end

    # The origins a `CORS` pipe allows. It holds only the pipe's
    # configuration: the origin of a request is returned to the caller,
    # never stored, because one pipe answers many requests at once.
    struct Origin
      def initialize(@origins : CORS::OriginList)
      end

      # The origin the request names in its `Origin` header.
      def of(request) : String?
        request.headers[Headers::ORIGIN]?
      end

      # Whether the request names an origin this list allows.
      def match?(request) : Bool
        request_origin = of(request)
        return false unless request_origin

        allows?(request_origin)
      end

      # Whether *request_origin* is allowed: any origin under `"*"`, and
      # otherwise one a listed string equals or a listed rule accepts.
      def allows?(request_origin : String) : Bool
        return false if @origins.empty?
        return true if any_origin?

        @origins.any? do |origin|
          origin.is_a?(String) ? origin == request_origin : origin.call(request_origin)
        end
      end

      def any_origin? : Bool
        @origins.includes? CORS::ANY_ORIGIN
      end
    end
  end
end
