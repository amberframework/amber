# Simplified integration with Amber controllers
module Amber::Schema
  # Mixin for controllers to add schema validation
  module ControllerIntegration
    # The content types `respond_with` can write when no response schema narrows them.
    SCHEMA_RESPONSE_CONTENT_TYPES = ["application/json", "application/cbor", "application/cose"]

    SCHEMA_FORMAT_BY_CONTENT_TYPE = {
      "application/json" => :json,
      "application/cbor" => :cbor,
      "application/cose" => :cose,
    }

    # :nodoc:
    # The media type parameters that describe each format's body, as
    # `MEDIA_TYPE_PARAMETERS` does for `respond_with` with a block. A media
    # range with these parameters names the format outright. Every COSE
    # response is a COSE_Encrypt0 message (`COSE.seal_object`), so RFC 9052's
    # `cose-type` for it is always `cose-encrypt0`.
    SCHEMA_FORMAT_PARAMETERS = {:json => "", :cbor => "", :cose => "cose-type=cose-encrypt0"}

    # Among types the client names outright with equal quality, the higher wins.
    SCHEMA_FORMAT_PREFERENCE = {:json => 0, :cbor => 1, :cose => 2}

    macro included
      # Instance property to store validated request data
      property request_data : ::Hash(::String, ::JSON::Any)? = nil

      # Store validation result
      property validation_result : ::Amber::Schema::LegacyResult? = nil

      # The typed, request-local schema instance. Its class-level field metadata
      # is compiled once and shared safely; its data and errors are never shared
      # between concurrent requests.
      property validated_schema : ::Amber::Schema::Definition? = nil

      @schema_action : ::String? = nil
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
        class {{ generated_name }} < ::Amber::Schema::Definition
          {{ block.body }}
        end
        {% bound_schema = generated_name %}
      {% end %}

      {{ "@@amber_request_schema_#{action.id}".id }} =
        ::Amber::Schema::Registry.register_request(
          {{ @type.name.stringify }},
          {{ action_name }},
          {{ bound_schema }}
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
        class {{ generated_name }} < ::Amber::Schema::Definition
          {{ block.body }}
        end
        {% bound_schema = generated_name %}
      {% end %}

      {{ "@@amber_response_schema_#{action.id}".id }} =
        ::Amber::Schema::Registry.register_response(
          {{ @type.name.stringify }},
          {{ action_name }},
          {{ bound_schema }},
          {{ status }},
          {{ description }}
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
      if error.is_a?(Amber::Schema::RequestParseError) && Amber::Support::ServerFault.status?(error.http_status)
        # A parser the application registered reports a fault of the server.
        message = Amber::Support::ServerFault.shows_details? ? error.message.to_s : Amber::Support::ServerFault::PUBLIC_MESSAGE
        return answer_server_fault(error.http_status, message, error.code, error.message.to_s, field: error.field, exception: error)
      end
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

    # Returns whether request schema validation ran and failed.
    def validation_failed? : Bool
      if result = @validation_result
        result.failure?
      else
        false
      end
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
        broken_rules = validation.errors.join("; ") { |error| "#{error.field}: #{error.message}" }
        answer_server_fault(500, "Response did not satisfy its declared schema", "response_schema_mismatch", broken_rules)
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

      selected_format = select_response_format(format, list_of_offered_content_types, !schema_entry.nil?)
      return if schema_entry && answer_unacceptable_format(selected_format, list_of_offered_content_types)

      response.status_code = status
      case selected_format
      when :cbor
        # Written straight to the response, sized first for its Content-Length.
        cbor_value = JSON::Any.new(response_data)
        response.content_type = "application/cbor"
        cbor_size = Amber::Schema::CBOR.encoded_size(cbor_value)
        response.content_length = cbor_size
        Amber::Schema::CBOR.write_sized_json(response, cbor_value, cbor_size.to_u32)
      when :cose
        unless provider = key_provider
          answer_server_fault(500, "COSE response handling is not configured", "cose_not_configured", "no COSE key provider is set")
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

    # Answers a fault of the server with *message*, a text Amber wrote, and a
    # request id. *detail*, its control characters escaped, and *exception*
    # go to the log with the same id.
    private def answer_server_fault(status : Int32, message : String, code : String, detail : String, *, field : String = "", exception : Exception? = nil) : Nil
      request_id = Amber::Support::ServerFault.new_request_id
      logged_exception = exception ? Amber::Support::LoggedException.for(exception) : nil
      ::Log.for("error").error(exception: logged_exception) do
        target = Amber::Pipe::Logger.escape_control_characters("#{request.method} #{request.path}")
        "Error #{status} - #{target} - Request ID: #{request_id} - #{message} (#{detail.inspect_unquoted})"
      end
      response.status_code = status
      response.content_type = "application/json"
      response.print Amber::Schema::ResponseFormatters::JSONResponse.new.error_response(status, message, code, request_id, field)
      context.content = ""
    end

    # Render with response validation (backward compatible)
    def render_validated(data : Hash(String, JSON::Any), status : Int32 = 200)
      respond_with(data, status)
    end

    # Automatic selection depends on Accept even when its absence picks
    # the default. Merge before either a representation or a 406 is sent.
    private def select_response_format(format : Symbol, list_of_offered_content_types : Array(String), has_schema : Bool) : Symbol?
      return format unless format == :auto

      Amber::Support::AcceptHeader.vary_by_accept(response.headers)
      if has_schema && (accept = request.headers["Accept"]?) && accept_header_has_ranges?(accept)
        return most_acceptable_format(accept, list_of_offered_content_types)
      end
      negotiate_schema_format(format, list_of_offered_content_types)
    end

    # A declared schema can reject an explicit format or an unsatisfied Accept.
    private def answer_unacceptable_format(selected_format : Symbol?, list_of_offered_content_types : Array(String)) : Bool
      return false if selected_format && list_of_offered_content_types.includes?(schema_content_type(selected_format))

      response.status_code = 406
      response.content_type = "application/json"
      error_detail = selected_format ? "The declared response schema does not provide #{schema_content_type(selected_format)}" : "The declared response schema cannot satisfy the Accept header"
      response.print Amber::Schema::ResponseFormatters::JSONResponse.new.error_response(
        406,
        error_detail,
        "response_media_type_not_acceptable"
      )
      context.content = ""
      true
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
    # hash. The body wins over the query, and the matched route over both
    # (`Amber::Router::Params.put_route_values_over`).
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
    # by its `source_name`. A field that names no source reads the body too,
    # except when the matched route has a parameter with the field's own name:
    # then it reads the route. A `source_name` that is a route parameter's name
    # is still a body key.
    #
    # Body keys no field reads are additional properties and are passed on
    # under their own name. The exception is a body key that carries the name
    # of a declared field, or the `source_name` of a field read from elsewhere:
    # passing it on would let the request body supply a value for a field
    # declared to come from somewhere else, so it is held back and listed in
    # `list_of_shadowing_keys`. A query key that carries the name of a declared
    # field without being a `Query` field's source is listed there too; it was
    # never passed on.
    #
    # An additional property that carries the name of a route parameter is
    # passed on with the matched route's value, so the body cannot name
    # another record than the address does.
    private def read_request_data_by_declared_source(schema_class : Amber::Schema::Definition.class) : RequestDataByDeclaredSource
      body_data = parse_request_body(schema_class)

      query_data = {} of String => JSON::Any
      request.query_params.each { |key, value| query_data[key] = JSON::Any.new(value) }

      fields = schema_class.fields
      # A route parameter may answer a field or an additional property, so a
      # route with parameters takes the general binding.
      if query_data.empty? && request.matched_route.params.empty? && fields.all? { |_, field| field.source.body? && !field.options.has_key?("source_name") }
        return bind_body_fields(fields, body_data)
      end
      bind_fields_by_source(schema_class, body_data, query_data)
    end

    # With no aliases, route parameters or other sources the declaration
    # itself is the index of consumed names. Keep its order, then append
    # extra keys.
    private def bind_body_fields(fields : Hash(String, Amber::Schema::Definition::FieldDef),
                                 body_data : Hash(String, JSON::Any)) : RequestDataByDeclaredSource
      map_of_body_fields = {} of String => JSON::Any
      fields.each_key do |name|
        if value = body_data[name]?
          map_of_body_fields[name] = value
        end
      end
      if map_of_body_fields.size < body_data.size
        body_data.each { |name, value| map_of_body_fields[name] = value unless fields.has_key?(name) }
      end
      RequestDataByDeclaredSource.new(map_of_body_fields, [] of String)
    end

    private def bind_fields_by_source(schema_class : Amber::Schema::Definition.class, body_data : Hash(String, JSON::Any),
                                      query_data : Hash(String, JSON::Any)) : RequestDataByDeclaredSource
      data = {} of String => JSON::Any
      consumed_body_fields = Set(String).new
      consumed_query_keys = Set(String).new
      source_names_outside_the_body = Set(String).new
      schema_class.fields.each do |name, field|
        source_name = field.options["source_name"]?.try(&.as_s?) || name
        source_names_outside_the_body << source_name unless field.source.body?
        value = case field.source
                when Amber::Schema::ParamSource::Path
                  route_value(source_name)
                when Amber::Schema::ParamSource::Query
                  consumed_query_keys << source_name
                  query_data[source_name]?
                when Amber::Schema::ParamSource::Header
                  request.headers[source_name]?.try { |header| JSON::Any.new(header) }
                when Amber::Schema::ParamSource::Cookie
                  Amber::Router::Cookies::Store.from_headers(request.headers)[source_name]?.try { |cookie| JSON::Any.new(cookie.value) }
                else
                  consumed_body_fields << source_name
                  value_in_address = route_value(name) unless field.has_a_declared_source?
                  value_in_address || body_data[source_name]?
                end
        data[name] = value if value
      end
      list_of_shadowing_keys = [] of String
      body_data.each do |name, value|
        next if consumed_body_fields.includes?(name)
        if schema_class.fields.has_key?(name) || source_names_outside_the_body.includes?(name)
          list_of_shadowing_keys << name
        else
          data[name] = route_value(name) || value
        end
      end
      query_data.each_key do |name|
        next if consumed_query_keys.includes?(name) || list_of_shadowing_keys.includes?(name)
        list_of_shadowing_keys << name if schema_class.fields.has_key?(name)
      end
      RequestDataByDeclaredSource.new(data, list_of_shadowing_keys)
    end

    # The matched route's value for one path parameter.
    private def route_value(name : String) : JSON::Any?
      request.matched_route[name]?.try { |value| JSON::Any.new(value) }
    end

    private def merge_unscoped_request_data(body_data : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      data = {} of String => JSON::Any
      request.query_params.each { |key, value| data[key] = JSON::Any.new(value) }
      data.merge!(body_data)
      Amber::Router::Params.put_route_values_over(data, request.matched_route.params) { |value| JSON::Any.new(value) }
    end

    # Parse request body based on content type
    private def parse_request_body(schema_class : Amber::Schema::Definition.class | Nil = nil) : Hash(String, JSON::Any)
      Amber::Schema::Parser::ParserRegistry.parse_request(request, schema_class)
    end

    # Picks the response format for `format: :auto` from the Accept header,
    # by the rules `respond_with` with a block uses (both read the header
    # through `Amber::Support::AcceptHeader`).
    #
    # Each offered content type gets the quality (`q`) of the most specific
    # media range that names it: the bare type beats `application/*`, which
    # beats `*/*`. `application/cose;cose-type="cose-encrypt0"`, which names
    # the COSE message Amber sends, beats even the bare type. A range with
    # any other parameter (`application/json;charset=utf-8`,
    # `application/cose;cose-type="cose-sign1"`) counts only when no other
    # range matches. A type with
    # `q=0` is never chosen; any weight above 0, even one RFC 9110 does not
    # allow (`5e-1`, `0.0004`), accepts the type, so a client that asks only
    # for COSE is not answered in plaintext. The highest quality wins; on equal quality, a
    # type the client names outright beats one it reaches through
    # `application/*`, which beats one it reaches through `*/*`. Among
    # types named outright with equal quality, COSE beats CBOR beats JSON;
    # among wildcard matches, JSON wins.
    #
    # When no offered type is acceptable on an endpoint without a response
    # schema, the answer falls back to the preferred format among all three or
    # the default offered format. With no `Accept` header, or only blank/empty
    # list elements, it returns `default_offered_format`.
    private def negotiate_schema_format(requested : Symbol, list_of_offered_content_types : Array(String)) : Symbol
      return requested unless requested == :auto
      accept = request.headers["Accept"]?
      return default_offered_format(list_of_offered_content_types) if accept.nil? || !accept_header_has_ranges?(accept)

      most_acceptable_format(accept, list_of_offered_content_types) ||
        most_acceptable_format(accept, SCHEMA_RESPONSE_CONTENT_TYPES) ||
        default_offered_format(list_of_offered_content_types)
    end

    private def accept_header_has_ranges?(accept : String) : Bool
      accept.each_char do |char|
        return true if char != ',' && !char.whitespace?
      end
      false
    end

    private def default_offered_format(list_of_offered_content_types : Array(String)) : Symbol
      return :json if list_of_offered_content_types.includes?("application/json")
      list_of_offered_content_types.each do |content_type|
        if format = SCHEMA_FORMAT_BY_CONTENT_TYPE[content_type]?
          return format
        end
      end
      :json
    end

    # The format among *list_of_content_types* the client accepts most, or nil
    # when it accepts none of them.
    private def most_acceptable_format(accept : String, list_of_content_types : Array(String)) : Symbol?
      # A single bare type has full quality and no competing range. Match
      # the entire field so parameters, weights and lists still get ranked.
      if exact_format = SCHEMA_FORMAT_BY_CONTENT_TYPE[accept]?
        return exact_format if list_of_content_types.includes?(accept)
      end

      best_format = nil
      best_score = 0
      list_of_content_types.each do |content_type|
        format = SCHEMA_FORMAT_BY_CONTENT_TYPE[content_type]?
        next unless format

        quality, specificity = accepted_quality(accept, content_type, SCHEMA_FORMAT_PARAMETERS[format])
        next unless quality > 0

        # Quality counts most (thousandths, as RFC 9110 allows three
        # decimals), then how specifically the range names the type, then
        # the tie-break preference.
        range_rank = Amber::Support::AcceptHeader.range_rank(specificity)
        preference = if range_rank == Amber::Support::AcceptHeader::BARE_TYPE
                       SCHEMA_FORMAT_PREFERENCE[format]
                     else
                       format == :json ? 1 : 0
                     end
        score = quality * 100 + range_rank * 10 + preference
        if score > best_score
          best_score = score
          best_format = format
        end
      end
      best_format
    end

    # The quality, in thousandths, the client gives *content_type* (a
    # lowercase media type whose body *format_parameters* describe), and the
    # specificity (an `Amber::Support::AcceptHeader` constant) of the media
    # range that set it, the most specific one that matches.
    private def accepted_quality(accept : String, content_type : String, format_parameters : String) : {Int32, Int32}
      offered = content_type.to_slice
      offered_parameters = format_parameters.to_slice
      best_specificity = Amber::Support::AcceptHeader::NO_MATCH
      best_quality = 0
      Amber::Support::AcceptHeader.each_media_range(accept, keeps_positive_weights: true) do |media_range, range_parameters, quality|
        specificity = Amber::Support::AcceptHeader.specificity(media_range, range_parameters, offered, offered_parameters)
        next unless specificity > best_specificity

        best_specificity = specificity
        best_quality = quality
      end
      {best_quality, best_specificity}
    end

    private def schema_content_type(format : Symbol) : String
      case format
      when :cbor then "application/cbor"
      when :cose then "application/cose"
      else            "application/json"
      end
    end

    private def enforce_schema_content_type!(schema_class : Amber::Schema::Definition.class) : Nil
      return unless Amber::Schema::Parser::ParserRegistry.request_has_body?(request)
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
