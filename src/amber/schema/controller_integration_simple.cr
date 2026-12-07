# Simplified integration with Amber controllers
module Amber::Schema
  # Mixin for controllers to add schema validation
  module ControllerIntegration
    # The content types `respond_with` can write when no response schema narrows them.
    SCHEMA_RESPONSE_CONTENT_TYPES = ["application/json", "application/cbor", "application/cose"]

    private WILDCARD_MEDIA_RANGE = "*/*".to_slice

    SCHEMA_FORMAT_BY_CONTENT_TYPE = {
      "application/json" => :json,
      "application/cbor" => :cbor,
      "application/cose" => :cose,
    }

    # Among types the client names outright with equal quality, the higher wins.
    SCHEMA_FORMAT_PREFERENCE = {:json => 0, :cbor => 1, :cose => 2}

    macro included
      # Instance property to store validated request data
      property request_data : Hash(String, JSON::Any)? = nil

      # Store validation result
      property validation_result : Amber::Schema::LegacyResult? = nil

      # The typed, request-local schema instance. Its class-level field metadata
      # is compiled once and shared safely; its data and errors are never shared
      # between concurrent requests.
      property validated_schema : Amber::Schema::Definition? = nil

      @schema_action : String? = nil
    end

    # Bind a reusable schema class to a controller action:
    #
    #   schema :create, CreateUserSchema
    #
    # Or define an action-local schema with the same field DSL:
    #
    #   schema :create do
    #     field :email, String, required: true, format: "email"
    #   end
    macro schema(action, schema_class = nil, &block)
      {% action_name = action.id.stringify %}
      {% generated_name = "AmberRequestSchema_#{action.id}".id %}

      {% if schema_class %}
        {% bound_schema = schema_class %}
      {% else %}
        class {{generated_name}} < ::Amber::Schema::Definition
          {{block.body}}
        end
        {% bound_schema = generated_name %}
      {% end %}

      {{"@@amber_request_schema_#{action.id}".id}} =
        ::Amber::Schema::Registry.register_request(
          {{@type.name.stringify}},
          {{action_name}},
          {{bound_schema}}
        )
    end

    # Response schemas use the same contract and are enforced before a response
    # is serialized.
    macro response_schema(action, schema_class = nil, status = 200, description = "Successful response", &block)
      {% action_name = action.id.stringify %}
      {% generated_name = "AmberResponseSchema_#{action.id}".id %}

      {% if schema_class %}
        {% bound_schema = schema_class %}
      {% else %}
        class {{generated_name}} < ::Amber::Schema::Definition
          {{block.body}}
        end
        {% bound_schema = generated_name %}
      {% end %}

      {{"@@amber_response_schema_#{action.id}".id}} =
        ::Amber::Schema::Registry.register_response(
          {{@type.name.stringify}},
          {{action_name}},
          {{bound_schema}},
          {{status}},
          {{description}}
        )
    end

    # Validate request against schema
    def validate_request(schema_name : String? = nil) : Amber::Schema::LegacyResult
      action = (schema_name || action_name).to_s
      schema_entry = Amber::Schema::Registry.request_schema(self.class.name, action)
      return Amber::Schema::LegacyResult.success(merge_request_data) unless schema_entry

      enforce_schema_content_type!(schema_entry.schema_class)

      schema_class = schema_entry.schema_class
      declared_source_data = read_request_data_by_declared_source(schema_class)
      schema = schema_entry.factory.call(declared_source_data.data)
      result = schema.validate
      @validated_schema = schema
      return result if schema_class.additional_properties? || declared_source_data.list_of_shadowing_keys.empty?

      # A closed schema rejects every body or query key it does not read. A
      # key that carries the name of a declared field without being that
      # field's source is such a key, although the field's name itself is
      # declared.
      list_of_errors = result.errors.dup
      declared_source_data.list_of_shadowing_keys.each do |shadowing_key|
        next if list_of_errors.any? { |error| error.field == shadowing_key && error.code == "unexpected_field" }
        list_of_errors << Amber::Schema::UnexpectedFieldError.new(shadowing_key)
      end
      Amber::Schema::LegacyResult.failure(list_of_errors)
    rescue ex : Amber::Schema::RequestParseError
      Amber::Schema::LegacyResult.failure([ex] of Amber::Schema::Error)
    rescue ex : Amber::Schema::SchemaDefinitionError
      error = Amber::Schema::RequestParseError.new(ex.message || "Unable to parse request body")
      Amber::Schema::LegacyResult.failure([error] of Amber::Schema::Error)
    end

    # Validate response against schema
    def validate_response(data : Hash(String, JSON::Any), status : Int32 = 200, schema_name : String? = nil) : Amber::Schema::LegacyResult
      action = (schema_name || @schema_action || action_name).to_s
      schema_entry = Amber::Schema::Registry.response_schema(self.class.name, action)
      return Amber::Schema::LegacyResult.success(data) unless schema_entry

      if status != schema_entry.status
        return Amber::Schema::LegacyResult.failure([
          Amber::Schema::CustomValidationError.new(
            "response.status",
            "Response status #{status} does not match declared status #{schema_entry.status}",
            "response_status_mismatch"
          ),
        ] of Amber::Schema::Error)
      end

      schema_entry.factory.call(data).validate
    end

    # Before filter to validate requests
    macro validate_schema(action = nil, required = true)
      # Kept for source compatibility. A declared schema is now enforced
      # automatically, so it cannot accidentally become documentation-only.
    end

    # Macro for auto validation (simplified)
    macro auto_validate
      # Kept for source compatibility. Registered schemas are always enforced.
    end

    # Called from the controller callback pipeline before user callbacks.
    def run_schema_validation(action : Symbol) : Nil
      @schema_action = action.to_s
      return unless Amber::Schema::Registry.request_schema(self.class.name, @schema_action.not_nil!)

      result = validate_request(@schema_action.not_nil!)
      @validation_result = result

      if result.success?
        @request_data = result.data
        return
      end

      handle_schema_validation_failure(action, result)
    end

    # Applications with an HTML form flow can override this hook to render the
    # form with `result.errors`. The default remains a machine-readable
    # contract response so API controllers fail closed without extra setup.
    protected def handle_schema_validation_failure(action : Symbol, result : Amber::Schema::LegacyResult) : Nil
      error = result.errors.first?
      response.status_code = error.is_a?(Amber::Schema::RequestParseError) ? error.http_status : 422
      response.content_type = "application/json"
      response.print Amber::Schema::ResponseFormatters::JSONResponse.new.unprocessable_entity(result.errors)
      context.content = ""
    end

    # Helper to access validated data (alias for request_data)
    def validated_params : Hash(String, JSON::Any)?
      @request_data
    end

    # Recover the concrete schema type and its generated typed getters.
    def validated_as(type : T.class) : T forall T
      schema = @validated_schema
      raise Amber::Schema::InvalidSchemaError.new("No validated request schema is available") unless schema
      unless schema.is_a?(T)
        raise Amber::Schema::InvalidSchemaError.new("Expected #{T}, got #{schema.class}")
      end
      schema.as(T)
    end

    # Helper to check if validation passed
    def validation_failed? : Bool
      @validation_result && @validation_result.failure?
    end

    # Respond with a NamedTuple, such as `respond_with({title: "latest", count: 1})`.
    #
    # The tuple has Symbol keys and may hold any JSON-serializable value
    # (Int32, arrays, nested tuples), so it goes through its own JSON form to
    # become the `Hash(String, JSON::Any)` that response validation reads.
    def respond_with(
      data : NamedTuple,
      status : Int32 = 200,
      schema_name : String? = nil,
      format : Symbol = :auto,
      key_provider : Amber::Schema::COSE::KeyProvider? = Amber::Schema::COSE.key_provider,
    )
      respond_with(Hash(String, JSON::Any).from_json(data.to_json), status, schema_name, format, key_provider)
    end

    # Respond with any JSON-serializable Hash, such as `Hash(String, String)`
    # or `Hash(Symbol, Int32)`. Its keys become strings and its values become
    # `JSON::Any`, the same way `to_json` would write them.
    def respond_with(
      data : Hash,
      status : Int32 = 200,
      schema_name : String? = nil,
      format : Symbol = :auto,
      key_provider : Amber::Schema::COSE::KeyProvider? = Amber::Schema::COSE.key_provider,
    )
      respond_with(Hash(String, JSON::Any).from_json(data.to_json), status, schema_name, format, key_provider)
    end

    # Respond with an empty object.
    def respond_with(
      data : Nil = nil,
      status : Int32 = 200,
      schema_name : String? = nil,
      format : Symbol = :auto,
      key_provider : Amber::Schema::COSE::KeyProvider? = Amber::Schema::COSE.key_provider,
    )
      respond_with({} of String => JSON::Any, status, schema_name, format, key_provider)
    end

    # Respond with schema-validated data in the format the client accepts
    # (JSON, CBOR or COSE).
    def respond_with(
      data : Hash(String, JSON::Any),
      status : Int32 = 200,
      schema_name : String? = nil,
      format : Symbol = :auto,
      key_provider : Amber::Schema::COSE::KeyProvider? = Amber::Schema::COSE.key_provider,
    )
      response_data = data

      validation = validate_response(response_data, status, schema_name)
      if validation.failure?
        response.status_code = 500
        response.content_type = "application/json"
        response.print Amber::Schema::ResponseFormatters::JSONResponse.new.error_response(
          500,
          "Response did not satisfy its declared schema",
          "response_schema_mismatch"
        )
        context.content = ""
        return
      end

      response_data = validation.data || response_data

      schema_entry = Amber::Schema::Registry.response_schema(
        self.class.name,
        (schema_name || @schema_action || action_name).to_s
      )
      list_of_offered_content_types = SCHEMA_RESPONSE_CONTENT_TYPES
      if schema_entry
        declared = schema_entry.schema_class.content_types
        list_of_offered_content_types = declared.empty? ? ["application/json"] : declared
      end

      selected_format = negotiate_schema_format(format, list_of_offered_content_types)
      if schema_entry
        selected_content_type = schema_content_type(selected_format)
        unless list_of_offered_content_types.includes?(selected_content_type)
          response.status_code = 406
          response.content_type = "application/json"
          response.print Amber::Schema::ResponseFormatters::JSONResponse.new.error_response(
            406,
            "The declared response schema does not provide #{selected_content_type}",
            "response_media_type_not_acceptable"
          )
          context.content = ""
          return
        end
      end

      response.status_code = status
      case selected_format
      when :cbor
        # Written straight to the response, sized first for its Content-Length.
        cbor_value = JSON::Any.new(response_data)
        response.content_type = "application/cbor"
        response.content_length = Amber::Schema::CBOR.encoded_size(cbor_value)
        Amber::Schema::CBOR.write_json(response, cbor_value)
      when :cose
        unless provider = key_provider
          response.status_code = 500
          response.content_type = "application/json"
          response.print Amber::Schema::ResponseFormatters::JSONResponse.new.error_response(
            500,
            "COSE response handling is not configured",
            "cose_not_configured"
          )
          context.content = ""
          return
        end
        response.content_type = "application/cose"
        response.headers["X-Amber-Wire-Format"] = "cose-encrypt0;alg=chacha20-poly1305;cbor=deterministic"
        sealed_message = Amber::Schema::COSE.seal_object(response_data, provider)
        response.content_length = sealed_message.encoded_size
        sealed_message.write(response)
      else
        response.content_type = "application/json"
        response.print response_data.to_json
      end
      response.close
    end

    # Render with response validation (backward compatible)
    def render_validated(data : Hash(String, JSON::Any), status : Int32 = 200)
      respond_with(data, status)
    end

    # Helper to create error response
    def respond_with_error(message : String, status : Int32 = 400, code : String? = nil)
      response_formatter = Amber::Schema::ResponseFormatters::JSONResponse.new
      response.status_code = status
      response.content_type = "application/json"
      response.print response_formatter.error_response(status, message, code)
      response.close
    end

    # Helper to respond with validation errors
    def respond_with_errors(errors : Array(Amber::Schema::Error), status : Int32 = 422)
      response_formatter = Amber::Schema::ResponseFormatters::JSONResponse.new
      response.status_code = status
      response.content_type = "application/json"
      response.print response_formatter.unprocessable_entity(errors)
      response.close
    end

    # Request data with no schema bound: path, query and body values in one
    # hash, the body winning.
    private def merge_request_data : Hash(String, JSON::Any)
      merge_unscoped_request_data(parse_request_body(nil))
    end

    # What a bound schema is given to validate, plus the body and query keys
    # that were kept away from it.
    private record RequestDataByDeclaredSource,
      data : Hash(String, JSON::Any),
      list_of_shadowing_keys : Array(String)

    # Reads each declared field from its declared source and from nowhere
    # else: a `Header` field from the header named by its `source_name`, a
    # `Path` field from the route, a `Query` field from the query string, a
    # `Cookie` field from the cookie, and a body field from the body key named
    # by its `source_name`.
    #
    # Body keys no field reads are additional properties and are passed on
    # under their own name. The exception is a body key that carries the name
    # of a declared field: passing it on would let the request body supply a
    # value for a field declared to come from somewhere else, so it is held
    # back and listed in `list_of_shadowing_keys`. A query key that carries
    # the name of a declared field without being a `Query` field's source is
    # listed there too; it was never passed on.
    private def read_request_data_by_declared_source(schema_class : Amber::Schema::Definition.class) : RequestDataByDeclaredSource
      body_data = parse_request_body(schema_class)

      route_data = {} of String => JSON::Any
      route_params_of_this_request.each { |key, value| route_data[key] = JSON::Any.new(value) }

      query_data = {} of String => JSON::Any
      request.query_params.each { |key, value| query_data[key] = JSON::Any.new(value) }

      data = {} of String => JSON::Any
      consumed_body_fields = Set(String).new
      consumed_query_keys = Set(String).new
      schema_class.fields.each do |name, field|
        source_name = field.options["source_name"]?.try(&.as_s?) || name
        value = case field.source
                when Amber::Schema::ParamSource::Path
                  route_data[source_name]?
                when Amber::Schema::ParamSource::Query
                  consumed_query_keys << source_name
                  query_data[source_name]?
                when Amber::Schema::ParamSource::Header
                  request.headers[source_name]?.try { |header| JSON::Any.new(header) }
                when Amber::Schema::ParamSource::Cookie
                  Amber::Router::Cookies::Store.from_headers(request.headers)[source_name]?.try { |cookie| JSON::Any.new(cookie.value) }
                else
                  consumed_body_fields << source_name
                  body_data[source_name]?
                end
        data[name] = value if value
      end
      list_of_shadowing_keys = [] of String
      body_data.each do |name, value|
        next if consumed_body_fields.includes?(name)
        if schema_class.fields.has_key?(name)
          list_of_shadowing_keys << name
        else
          data[name] = value
        end
      end
      query_data.each_key do |name|
        next if consumed_query_keys.includes?(name) || list_of_shadowing_keys.includes?(name)
        list_of_shadowing_keys << name if schema_class.fields.has_key?(name)
      end
      RequestDataByDeclaredSource.new(data, list_of_shadowing_keys)
    end

    # The path parameters of the matched route, or none when the request
    # matched no route.
    private def route_params_of_this_request : Hash(String, String)
      route = request.matched_route.payload?
      return {} of String => String unless route
      request.matched_route.params
    end

    private def merge_unscoped_request_data(body_data : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      data = {} of String => JSON::Any
      route_params_of_this_request.each { |key, value| data[key] = JSON::Any.new(value) }
      request.query_params.each { |key, value| data[key] = JSON::Any.new(value) }
      data.merge!(body_data)
      data
    end

    # Parse request body based on content type
    private def parse_request_body(schema_class : Amber::Schema::Definition.class | Nil = nil) : Hash(String, JSON::Any)
      Amber::Schema::Parser::ParserRegistry.parse_request(request, schema_class)
    end

    # Picks the response format for `format: :auto` from the Accept header.
    #
    # Each offered content type gets the quality (`q`) of the most specific
    # media range that names it: an exact type beats `application/*`, which
    # beats `*/*`. The highest quality wins, and a type the client names
    # outright beats one it reaches through a wildcard. Among exact matches of
    # equal quality, COSE beats CBOR beats JSON; among wildcard matches, JSON
    # wins. A type with `q=0` is never chosen.
    #
    # When no offered type is acceptable, the answer is the format the client
    # prefers among all three, so a response schema can refuse it with 406.
    # With no Accept header, or none of the three acceptable, it is JSON.
    private def negotiate_schema_format(requested : Symbol, list_of_offered_content_types : Array(String)) : Symbol
      return requested unless requested == :auto
      accept = request.headers["Accept"]?
      return :json unless accept

      most_acceptable_format(accept, list_of_offered_content_types) ||
        most_acceptable_format(accept, SCHEMA_RESPONSE_CONTENT_TYPES) ||
        :json
    end

    # The format among *list_of_content_types* the client accepts most, or nil
    # when it accepts none of them.
    private def most_acceptable_format(accept : String, list_of_content_types : Array(String)) : Symbol?
      best_format = nil
      best_score = 0
      list_of_content_types.each do |content_type|
        format = SCHEMA_FORMAT_BY_CONTENT_TYPE[content_type]?
        next unless format

        quality, specificity = accepted_quality(accept, content_type)
        next unless quality > 0.0

        # Quality counts most (RFC 9110 allows three decimals), then whether
        # the client named the type outright, then the tie-break preference.
        is_named_outright = specificity == 2
        preference = if is_named_outright
                       SCHEMA_FORMAT_PREFERENCE[format]
                     else
                       format == :json ? 1 : 0
                     end
        score = (quality * 1000).round.to_i * 100 + (is_named_outright ? 10 : 0) + preference
        if score > best_score
          best_score = score
          best_format = format
        end
      end
      best_format
    end

    # The quality the client gives *content_type* (a lowercase media type),
    # and how specific the matching range of the *accept* header was: 2 for
    # an exact type, 1 for `type/*`, 0 for `*/*`, -1 when no range matches.
    # Media ranges compare without regard to case.
    private def accepted_quality(accept : String, content_type : String) : Tuple(Float64, Int32)
      offered = content_type.to_slice
      slash_index = offered.index('/'.ord.to_u8) || offered.size
      best_specificity = -1
      best_quality = 0.0
      each_accept_media_range(accept) do |media_range, quality|
        specificity = if same_ascii_text?(media_range, offered)
                        2
                      elsif media_range.size == slash_index + 2 && media_range[slash_index] === '/' &&
                            media_range[slash_index + 1] === '*' && same_ascii_text?(media_range[0, slash_index], offered[0, slash_index])
                        1
                      elsif media_range == WILDCARD_MEDIA_RANGE
                        0
                      else
                        -1
                      end
        next unless specificity > best_specificity

        best_specificity = specificity
        best_quality = quality
      end
      {best_quality, best_specificity}
    end

    # Yields each media range of an Accept header, as the header's own bytes
    # without surrounding whitespace, with its quality (`q`, clamped to 0.0
    # through 1.0; 1.0 when absent, 0.0 when unreadable). Empty ranges are
    # skipped. The header is read in place, so only a `q` value allocates.
    private def each_accept_media_range(accept : String, & : Bytes, Float64 ->) : Nil
      header = accept.to_slice
      segment_start = 0
      while segment_start <= header.size
        segment_end = header.index(','.ord.to_u8, segment_start) || header.size
        segment = header[segment_start, segment_end - segment_start]
        segment_start = segment_end + 1

        parameters_index = segment.index(';'.ord.to_u8)
        media_range = trim_whitespace(parameters_index ? segment[0, parameters_index] : segment)
        next if media_range.empty?

        quality = parameters_index ? accept_parameters_quality(segment[parameters_index + 1..]) : 1.0
        yield media_range, quality
      end
    end

    # The quality named by the `q` parameter among *parameters* (the text
    # after a media range's first `;`). The last `q` counts, as before.
    private def accept_parameters_quality(parameters : Bytes) : Float64
      quality = 1.0
      parameter_start = 0
      while parameter_start <= parameters.size
        parameter_end = parameters.index(';'.ord.to_u8, parameter_start) || parameters.size
        parameter = parameters[parameter_start, parameter_end - parameter_start]
        parameter_start = parameter_end + 1

        equals_index = parameter.index('='.ord.to_u8)
        name = trim_whitespace(equals_index ? parameter[0, equals_index] : parameter)
        next unless name.size == 1 && (name[0] === 'q' || name[0] === 'Q')

        value = equals_index ? trim_whitespace(parameter[equals_index + 1..]) : Bytes.empty
        parsed_quality = String.new(value).to_f?
        quality = parsed_quality ? parsed_quality.clamp(0.0, 1.0) : 0.0
      end
      quality
    end

    # Strips whitespace from both ends of *bytes*, as `String#strip` would:
    # ASCII whitespace in place, and any Unicode whitespace through
    # `String#strip` when the bytes hold a non-ASCII character.
    private def trim_whitespace(bytes : Bytes) : Bytes
      return String.new(bytes).strip.to_slice if bytes.any? { |byte| byte >= 0x80 }

      first = 0
      last = bytes.size
      while first < last && bytes[first].unsafe_chr.ascii_whitespace?
        first += 1
      end
      while last > first && bytes[last - 1].unsafe_chr.ascii_whitespace?
        last -= 1
      end
      bytes[first, last - first]
    end

    # Whether *text* equals *lowercase*, ignoring the case of ASCII letters.
    private def same_ascii_text?(text : Bytes, lowercase : Bytes) : Bool
      return false unless text.size == lowercase.size
      text.size.times do |index|
        return false unless text[index].unsafe_chr.downcase == lowercase[index].unsafe_chr
      end
      true
    end

    private def schema_content_type(format : Symbol) : String
      case format
      when :cbor then "application/cbor"
      when :cose then "application/cose"
      else            "application/json"
      end
    end

    private def enforce_schema_content_type!(schema_class : Amber::Schema::Definition.class) : Nil
      return unless request.body
      declared = schema_class.content_types
      allowed = declared.empty? ? ["application/json"] : declared
      actual = (request.headers["Content-Type"]? || "").split(';', 2).first.downcase.strip
      raise Amber::Schema::UnsupportedMediaTypeError.new(actual.empty? ? "missing" : actual) unless allowed.includes?(actual)
    end

    # Get current action name from the context
    private def action_name : String
      # Extract action name from route
      # This assumes route follows pattern "ControllerName#action"
      if route_resource = context.route.resource
        parts = route_resource.split("#")
        parts.last? || "unknown"
      else
        "unknown"
      end
    end
  end
end
