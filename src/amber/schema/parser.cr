# Base parser module for transforming and coercing data

module Amber::Schema
  module Parser
    # Base class for all parsers
    abstract class Base
      abstract def parse(value : JSON::Any) : JSON::Any
      abstract def can_parse?(value : JSON::Any) : Bool
    end

    # Registry for content-type based parser selection
    class ParserRegistry
      # An application-supplied parser for one request media type. It reads
      # the raw request body and returns the fields the schema validates.
      alias RequestBodyParser = Proc(IO, Hash(String, JSON::Any))

      class_property parsers = {} of String => String
      class_getter request_body_parsers = {} of String => RequestBodyParser

      # Register a parser for a content type
      def self.register(content_type : String, parser_name : String)
        parsers[normalize_content_type(content_type)] = parser_name
      end

      # Opts an application into parsing a request media type that Amber does
      # not parse by default, such as XML. Call it once at boot, for example
      # in `config/initializers/request_body_parsers.cr`:
      #
      # ```
      # Amber::Schema::Parser::ParserRegistry.register_body_parser("application/xml") do |body|
      #   MyXMLReader.read_fields(body) # => Hash(String, JSON::Any)
      # end
      # ```
      #
      # The schema for the action must also list the media type in its
      # `content_type` declaration. The parser reads the body through a
      # stream capped at `params.max_document_body_bytes`, and Amber drains
      # whatever it leaves unread through the same cap; a longer body is
      # answered with 400 `parameter_limit_exceeded`. A parser that raises
      # `Amber::Schema::RequestParseError` is answered with that error as
      # raised, so its message is for the client. To say that the body is
      # malformed without a text of its own, a parser raises
      # `Amber::Schema::MalformedBodyError`: the client gets 400
      # `invalid_request_body` and "Malformed request body", and the
      # exception goes to the log with the request id that the answer shows.
      # The standard library's syntax errors (`JSON::ParseException`,
      # `XML::Error`, multipart and `Compress::*::Error`) and a body that
      # cannot be read are answered the same way. So is
      # `InvalidByteSequenceError`, which `JSON.parse(body)` raises for a body
      # that is not UTF-8: Amber checks the body, and with a valid one the
      # same class is a fault of the server. Any other exception is a
      # fault of the server, answered with 500, so a parser rescues its
      # library's syntax error and raises one of the two classes above:
      #
      # ```
      # Amber::Schema::Parser::ParserRegistry.register_body_parser("application/xml") do |body|
      #   MyXMLReader.read_fields(body)
      # rescue error : MyXMLReader::SyntaxError
      #   raise Amber::Schema::MalformedBodyError.new(error.message, cause: error)
      # end
      # ```
      #
      # Media types without a registered parser keep their default answer; XML
      # types are answered with 415.
      def self.register_body_parser(content_type : String, &parser : IO -> Hash(String, JSON::Any)) : Nil
        request_body_parsers[normalize_content_type(content_type)] = parser
      end

      # Get parser name for content type
      def self.get(content_type : String?) : String?
        return unless content_type
        normalized = normalize_content_type(content_type)
        parsers[normalized]?
      end

      # Parse request based on content type. The whole parse runs through
      # `HTTP::Request#guard_body_read`, so a rejected body stays rejected for
      # every later read of that request.
      def self.parse_request(request : HTTP::Request, schema_class : Definition.class | Nil = nil) : Hash(String, JSON::Any)
        request.guard_body_read do
          reject_unsupported_media_type!(request, schema_class)
          request.schema_request_data { parse_request_once(request, schema_class) }
        end
      end

      # Returns whether *request* carries a body payload or declares a
      # `Content-Type` header. An empty body with `Content-Length: 0` or an
      # empty `IO::Memory` and no `Content-Type` header has no body to validate
      # or parse.
      def self.request_has_body?(request : HTTP::Request) : Bool
        body = request.body
        return false unless body

        content_type = request.headers["Content-Type"]?
        return true if content_type && !content_type.blank?

        if body.is_a?(IO::Memory) && body.size > 0
          return true
        end

        begin
          if content_length = request.content_length
            return content_length > 0
          end
        rescue ArgumentError | OverflowError
          return true
        end

        return false if body.is_a?(IO::Memory)

        true
      end

      # A schema accepts only the media types the registry knows, including
      # those with a registered body parser. This runs
      # on every call, before cached request data is returned.
      private def self.reject_unsupported_media_type!(request : HTTP::Request, schema_class : Definition.class | Nil) : Nil
        return unless schema_class && request_has_body?(request)
        content_type = request.headers["Content-Type"]?
        return if get(content_type)

        media_type = normalize_content_type(content_type || "")
        return if request_body_parsers.has_key?(media_type)
        raise UnsupportedMediaTypeError.new(media_type.empty? ? "missing" : media_type)
      end

      private def self.parse_request_once(request : HTTP::Request, schema_class : Definition.class | Nil) : Hash(String, JSON::Any)
        content_type = request.headers["Content-Type"]?
        media_type = normalize_content_type(content_type || "")
        if request_body_parser = request_body_parsers[media_type]?
          return parse_with_registered_parser(request, request_body_parser)
        end

        if request_has_body?(request) && xml_media_type?(media_type)
          raise UnsupportedMediaTypeError.new(media_type)
        end

        parser_name = get(content_type)

        case parser_name
        when "json"
          parse_json_request(request)
        when "query"
          parse_query_request(request)
        when "cbor"
          request.guard_body_read { parse_cbor_body(request, max_document_body_bytes(request)) }
        when "cose"
          provider = COSE.key_provider || raise RequestParseError.new(
            "COSE request handling is not configured",
            "cose_not_configured",
            503
          )
          request.guard_body_read { COSE.decrypt_object(request.body || IO::Memory.new, provider, max_document_body_bytes(request)) }
        else
          parse_unrecognized_type(request, schema_class, media_type)
        end
      rescue ex : Amber::Exceptions::BadRequest
        raise bad_request_error(ex)
        # Any other exception is the server's fault. It is raised as it is, so
        # that it is answered and logged as a server error (decision record
        # 0047). The readers above answer a body they cannot read with 400.
      end

      private def self.parse_unrecognized_type(request : HTTP::Request, schema_class : Definition.class | Nil, media_type : String) : Hash(String, JSON::Any)
        return {} of String => JSON::Any unless request_has_body?(request)
        if schema_class
          raise UnsupportedMediaTypeError.new(media_type.empty? ? "missing" : media_type)
        end

        # Backward-compatible standalone parser behavior. Controller-bound
        # schemas enforce declared media types before reaching this fallback.
        body = request.read_document_body
        if body.starts_with?("{") || body.starts_with?("[")
          parse_json_body(body)
        else
          {} of String => JSON::Any
        end
      end

      # The fixed-length reader caps the view at this body's last byte.
      # Peek and consume through the outer reader so expiry, retirement
      # and a failed read still apply. A partial view stays on the stream.
      # The decoder applies its own size cap to the view and the stream alike.
      private def self.parse_cbor_body(request : HTTP::Request, limit : UInt32) : Hash(String, JSON::Any)
        body = request.body || IO::Memory.new
        fixed = body.is_a?(Amber::Server::RequestBodyWithDeadline) ? body.body : body
        fixed = fixed.wrapped_body if fixed.is_a?(Amber::Server::RetirableRequestBody)
        if fixed.is_a?(HTTP::FixedLengthContent) && 0 < fixed.read_remaining <= limit
          if (bytes = body.peek) && bytes.size == fixed.read_remaining
            view = IO::Memory.new(bytes, false)
            begin
              return CBOR.decode_object(view, limit)
            ensure
              # On malformed input leave precisely the unread suffix.
              body.skip(view.pos)
            end
          end
        end
        CBOR.decode_object(body, limit)
      rescue ex : IO::Error
        raise ex unless Amber::Support::RefusedBody.read_failure?(ex, body)
        raise CBOR::DecodeError.new(Amber::Support::RefusedBody.text_for_client(Amber::Support::RefusedBody::UNREADABLE, ex))
      end

      private def self.max_document_body_bytes(request : HTTP::Request) : UInt32
        request.param_budget.limits.max_document_body_bytes
      end

      private def self.bad_request_error(ex : Amber::Exceptions::BadRequest) : RequestParseError
        message = ex.message || "The request body could not be parsed"
        code = if ex.is_a?(Amber::Exceptions::ParameterLimitExceeded)
                 "parameter_limit_exceeded"
               elsif ex.is_a?(Amber::Exceptions::UnsupportedCharset)
                 "unsupported_media_type"
               else
                 "invalid_request_body"
               end
        RequestParseError.new(message, code, ex.status_code)
      end

      # Parse JSON request
      private def self.parse_json_request(request : HTTP::Request) : Hash(String, JSON::Any)
        body = request.read_document_body
        parse_json_body(body)
      end

      # Parse JSON body string
      private def self.parse_json_body(body : String) : Hash(String, JSON::Any)
        JSONParser.parse_request_body(body)
      end

      # Parse query string request
      private def self.parse_query_request(request : HTTP::Request) : Hash(String, JSON::Any)
        content_type = request.headers["Content-Type"]?

        if Amber::Router::Params.media_type?(content_type, Amber::Router::Params::MULTIPART_FORM)
          # Routing and CSRF may already have consumed the multipart body.
          # Reuse Amber's cached multi-value fields and files instead of parsing it twice.
          MultipartParser.parse_router_params(request.params.multipart_form_params, request.params.files, request.param_budget)
        elsif Amber::Router::Params.media_type?(content_type, Amber::Router::Params::URL_ENCODED_FORM)
          # Routing inspects URL-encoded fields for `_method`, so the raw body
          # may already be consumed. Amber::Router::Params caches that parse.
          QueryParser.parse_admitted_params(request.params.form_params, request.param_budget)
        else
          # Default to query parameters
          QueryParser.parse_admitted_params(request.query_params, request.param_budget)
        end
      end

      # Runs an application-registered parser. `Amber::Support::RefusedBody`
      # decides which of its exceptions are the client's fault (decision
      # record 0047). The parser reads the body through a `BoundedIO` capped at
      # `max_document_body_bytes`, and whatever it leaves unread is drained
      # through the same cap, so a parser that stops early cannot accept a body
      # over the limit.
      private def self.parse_with_registered_parser(request : HTTP::Request, request_body_parser : RequestBodyParser) : Hash(String, JSON::Any)
        request_body = request.body
        return {} of String => JSON::Any unless request_body

        max_bytes = max_document_body_bytes(request)
        bounded_body = Amber::Router::Parsers::BoundedIO.new(request_body, max_bytes, "max_document_body_bytes", checks_utf8: true)
        begin
          fields = request_body_parser.call(bounded_body)
          bounded_body.skip_to_end
          fields
        rescue ex
          raise Amber::Support::RefusedBody.error_for(ex, bounded_body)
        end
      end

      # Amber V2 parses request bodies as JSON and form data. By default XML
      # bodies (`application/xml`, `text/xml`, and any `+xml` suffix type)
      # are answered with 415 Unsupported Media Type, so no XML parser is
      # linked into applications. An application opts in to XML with
      # `register_body_parser`.
      def self.xml_media_type?(media_type : String) : Bool
        media_type == "application/xml" ||
          media_type == "text/xml" ||
          media_type.ends_with?("+xml")
      end

      # The media type of *content_type*, without parameters such as
      # `charset`, stripped and lowercased. A value that is already a bare
      # lowercase media type, as most clients send, is returned as it is,
      # without allocating.
      private def self.normalize_content_type(content_type : String) : String
        separator_index = content_type.byte_index(';'.ord)
        media_type = separator_index ? content_type.byte_slice(0, separator_index) : content_type
        media_type = media_type.strip
        # Non-ASCII letters may lowercase too, so any such byte goes through `downcase`.
        media_type.each_byte { |byte| return media_type.downcase if byte >= 0x80 || byte.unsafe_chr.ascii_uppercase? }
        media_type
      end
    end

    # Default parser registrations
    ParserRegistry.register("application/json", "json")
    ParserRegistry.register("text/json", "json")
    ParserRegistry.register("application/x-www-form-urlencoded", "query")
    ParserRegistry.register("multipart/form-data", "query")
    ParserRegistry.register("application/cbor", "cbor")
    ParserRegistry.register("application/cose", "cose")

    # Parser context with access to full data and schema
    class Context
      getter data : Hash(String, JSON::Any)
      getter schema : Definition
      getter errors : Array(Error) = [] of Error

      def initialize(@data : Hash(String, JSON::Any), @schema : Definition)
      end

      def add_error(error : Error)
        @errors << error
      end

      def has_errors?
        !@errors.empty?
      end
    end

    # Type coercion parser
    class TypeCoercion < Base
      def initialize(@target_type : T.class) forall T
      end

      def parse(value : JSON::Any) : JSON::Any
        case @target_type
        when String.class
          parse_string(value)
        when Int32.class, Int64.class
          parse_integer(value)
        when Float32.class, Float64.class
          parse_float(value)
        when Bool.class
          parse_boolean(value)
        when Time.class
          parse_time(value)
        when Array.class
          parse_array(value)
        when Hash.class
          parse_hash(value)
        else
          value
        end
      end

      def can_parse?(value : JSON::Any) : Bool
        true # Type coercion always attempts to parse
      end

      private def parse_string(value : JSON::Any) : JSON::Any
        case value.raw
        when String
          value
        when Number
          JSON::Any.new(value.raw.to_s)
        when Bool
          JSON::Any.new(value.raw.to_s)
        else
          value
        end
      end

      private def parse_integer(value : JSON::Any) : JSON::Any
        case value.raw
        when Int
          value
        when Float
          JSON::Any.new(value.raw.to_i64)
        when String
          if parsed = value.as_s.to_i64?
            JSON::Any.new(parsed)
          else
            value
          end
        else
          value
        end
      end

      private def parse_float(value : JSON::Any) : JSON::Any
        case value.raw
        when Number
          JSON::Any.new(value.raw.to_f64)
        when String
          if parsed = value.as_s.to_f64?
            JSON::Any.new(parsed)
          else
            value
          end
        else
          value
        end
      end

      private def parse_boolean(value : JSON::Any) : JSON::Any
        case value.raw
        when Bool
          value
        when String
          case value.as_s.downcase
          when "true", "1", "yes", "on"
            JSON::Any.new(true)
          when "false", "0", "no", "off"
            JSON::Any.new(false)
          else
            value
          end
        when Number
          JSON::Any.new(value.raw != 0)
        else
          value
        end
      end

      private def parse_time(value : JSON::Any) : JSON::Any
        case value.raw
        when String
          if parsed = Time.parse_iso8601(value.as_s)
            JSON::Any.new(parsed.to_s)
          else
            value
          end
        else
          value
        end
      rescue
        value
      end

      private def parse_array(value : JSON::Any) : JSON::Any
        case value.raw
        when Array
          value
        when String
          # Try to parse JSON array
          if value.as_s.starts_with?("[") && value.as_s.ends_with?("]")
            JSON.parse(value.as_s)
          else
            # Convert comma-separated values to array
            items = value.as_s.split(",").map(&.strip)
            JSON::Any.new(items.map { |item| JSON::Any.new(item) })
          end
        else
          JSON::Any.new([value])
        end
      rescue
        value
      end

      private def parse_hash(value : JSON::Any) : JSON::Any
        case value.raw
        when Hash
          value
        when String
          # Try to parse JSON object
          if value.as_s.starts_with?("{") && value.as_s.ends_with?("}")
            JSON.parse(value.as_s)
          else
            value
          end
        else
          value
        end
      rescue
        value
      end
    end

    # Transformation parser that applies custom transformations
    class Transform < Base
      def initialize(&@block : JSON::Any -> JSON::Any)
      end

      def parse(value : JSON::Any) : JSON::Any
        @block.call(value)
      end

      def can_parse?(value : JSON::Any) : Bool
        true
      end
    end

    # Chain multiple parsers together
    class Chain < Base
      getter parsers : Array(Base) = [] of Base

      def initialize(@parsers : Array(Base))
      end

      def parse(value : JSON::Any) : JSON::Any
        @parsers.reduce(value) do |current_value, parser|
          if parser.can_parse?(current_value)
            parser.parse(current_value)
          else
            current_value
          end
        end
      end

      def can_parse?(value : JSON::Any) : Bool
        @parsers.any? { |parser| parser.can_parse?(value) }
      end
    end
  end
end

require "./parsers/multipart_parser"
