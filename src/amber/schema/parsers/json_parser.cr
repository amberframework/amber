require "../../router/json_request_object"

# JSON parser for request bodies
module Amber::Schema::Parser
  class JSONParser < Base
    # Instance methods for Parser::Base interface
    def parse(value : JSON::Any) : JSON::Any
      # If it's already JSON::Any, return as-is
      value
    end

    def can_parse?(value : JSON::Any) : Bool
      true
    end

    # Class methods for parsing different input types

    # Reads one JSON document into the fields that a schema validates. An empty
    # string has none, an array is the field `data`, and a plain value the
    # field `value`.
    #
    # Raises `MalformedBodyError` with the reason for text that is not JSON,
    # holds a raw NUL, is not UTF-8, or nests deeper than Amber's limit, the
    # one for request bodies. A registered body parser can therefore call it
    # without a rescue of its own: the client gets 400.
    #
    # ```
    # Amber::Schema::Parser::JSONParser.parse_string(%({"name":"Rex"}))["name"].as_s # => "Rex"
    # ```
    def self.parse_string(json_string : String) : Hash(String, JSON::Any)
      raise MalformedBodyError.new("Invalid JSON: the text is not valid UTF-8") unless json_string.valid_encoding?

      read_document(json_string)
    rescue ex : JSON::ParseException
      raise create_parse_error(json_string, ex)
    end

    # Parse HTTP request body
    def self.parse_request(request : HTTP::Request) : Hash(String, JSON::Any)
      request.guard_body_read { parse_request_body(request.read_document_body) }
    end

    # Reads a request body as `.parse_string` does and refuses the same texts,
    # one that is not UTF-8 included (RFC 8259 section 8.1), but raises
    # `RequestParseError` (400) with a text for the client.
    def self.parse_request_body(body : String) : Hash(String, JSON::Any)
      raise RequestParseError.new("Invalid JSON request body") unless body.valid_encoding?

      read_document(body)
    rescue JSON::ParseException
      raise RequestParseError.new("Invalid JSON request body")
    end

    # Applies the request nesting limit to each object member or the entire
    # non-object root.
    private def self.read_document(body : String) : Hash(String, JSON::Any)
      return {} of String => JSON::Any if body.empty?

      pull = Amber::Router::JSONRequestObject.pull_parser(body)
      document = JSON::Any.new(pull)
      pull.raise("Expected the end of the JSON body") unless pull.kind.eof?
      extract_fields(document)
    end

    # Preserves lexical numbers in nested form fields until schema conversion.
    def self.parse_params(params : HTTP::Params, limits : Amber::Configuration::ParamsConfig = Amber.settings.params) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      budget = Amber::Router::Parsers::ParamBudget.new(limits)

      params.each do |key, value|
        budget.admit!(key, value)
        QueryParser.set_nested_value(result, key, budget) { parse_value(value) }
      end

      result
    end

    # Parses a raw multipart `HTTP::Request` body directly through
    # `MultipartParser.parse_multipart_request`, returning nested schema fields
    # and file metadata including `content` and `headers`. Each text field is
    # read by `QueryParser.parse_value`: `true` and `false` become booleans,
    # text that starts with `{` or `[` and parses as JSON becomes that value,
    # and any other text, numbers included, stays a string until the schema
    # converts it by the field's declared type.
    #
    # Call this on an unread request; routes that already parsed the request
    # body through routing or CSRF should use `ParserRegistry.parse_request`
    # so the cached parse and `request.param_budget` are reused.
    def self.parse_multipart(request : HTTP::Request, limits : Amber::Configuration::ParamsConfig? = nil) : Hash(String, JSON::Any)
      budget = limits ? Amber::Router::Parsers::ParamBudget.new(limits) : request.param_budget
      MultipartParser.parse_multipart_request(request, budget)
    end

    # Preserves numeric text and file metadata in multipart fields.
    def self.parse_multipart(params : Hash(String, String | Array(String)) | Hash(String, String | Array(String) | HTTP::FormData::Part), limits : Amber::Configuration::ParamsConfig = Amber.settings.params) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any
      budget = Amber::Router::Parsers::ParamBudget.new(limits)

      params.each do |key, value|
        budget.admit!(key)
        case value
        when String
          budget.check_value!(value)
          QueryParser.set_nested_value(result, key, budget) { parse_value(value) }
        when Array(String)
          # The key was admitted once above; every further element counts too.
          value.each_with_index do |element, index|
            budget.admit!(key) if index > 0
            budget.check_value!(element)
          end
          QueryParser.set_nested_array(result, key, budget) do
            value.map { |element| parse_value(element) }
          end
        when HTTP::FormData::Part
          # Handle file uploads, checking the key shape and slot before reading the body.
          QueryParser.set_nested_value(result, key, budget) do
            content = budget.read_file(value.body)
            JSON::Any.new({
              "filename"     => JSON::Any.new(value.filename || ""),
              "content_type" => JSON::Any.new(value.headers["Content-Type"]? || "application/octet-stream"),
              "size"         => JSON::Any.new(content.bytesize.to_i64),
            } of String => JSON::Any)
          end
        end
      end

      result
    end

    # Extract fields from JSON structure based on schema definition
    def self.extract_fields(json : JSON::Any, schema : Definition? = nil) : Hash(String, JSON::Any)
      case json.raw
      when Hash
        extract_from_hash(json.as_h, schema)
      when Array
        # If root is array, wrap in data key
        {"data" => json}
      else
        # If root is primitive, wrap in value key
        {"value" => json}
      end
    end

    # Extract fields from hash with aliasing support
    private def self.extract_from_hash(hash : Hash(String, JSON::Any), schema : Definition? = nil) : Hash(String, JSON::Any)
      result = {} of String => JSON::Any

      if schema
        # Use schema definition to guide extraction
        schema.class.fields.each do |field_name, field_def|
          # Check for 'as' option for aliasing
          source_name = field_def.options["as"]?.try(&.as_s) || field_name

          if hash.has_key?(source_name)
            result[field_name] = process_field_value(hash[source_name], field_def)
          elsif hash.has_key?(field_name)
            result[field_name] = process_field_value(hash[field_name], field_def)
          end
        end

        # Include any extra fields not in schema (for flexibility)
        hash.each do |key, value|
          unless result.has_key?(key)
            result[key] = value
          end
        end
      else
        # No schema, include all fields
        result = hash
      end

      result
    end

    # Process field value according to field definition
    private def self.process_field_value(value : JSON::Any, field_def : Definition::FieldDef) : JSON::Any
      # Handle nested schemas
      if field_def.options["nested_schema"]?
        case value.raw
        when Hash
          value # Keep as JSON::Any for nested schema to process
        else
          raise SchemaDefinitionError.new("Expected object for nested schema field '#{field_def.name}', got #{value.raw.class}")
        end
      else
        value
      end
    end

    # Parse string value to appropriate JSON type
    private def self.parse_value(value : String) : JSON::Any
      # Empty string = nil (for form compatibility)
      return JSON::Any.new(nil) if value.empty?

      # Try boolean
      return JSON::Any.new(true) if value.downcase == "true"
      return JSON::Any.new(false) if value.downcase == "false"

      # Try null
      return JSON::Any.new(nil) if value.downcase == "null"

      # Numeric fields stay textual until the schema chooses a type.
      # Try to parse as JSON (for nested objects/arrays in query strings)
      if (value.starts_with?("{") && value.ends_with?("}")) ||
         (value.starts_with?("[") && value.ends_with?("]"))
        begin
          return JSON.parse(value)
        rescue JSON::ParseException
          # Not valid JSON, treat as string
        end
      end

      # Default to string
      JSON::Any.new(value)
    end

    # Validate JSON against schema (used for error reporting)
    def self.validate_json(json : JSON::Any, schema : Definition) : Array(Error)
      errors = [] of Error

      case json.raw
      when Hash
        validate_object(json.as_h, schema, errors)
      else
        errors << TypeMismatchError.new("", "Object", json.raw.class.to_s)
      end

      errors
    end

    # Validate object against schema
    private def self.validate_object(obj : Hash(String, JSON::Any), schema : Definition, errors : Array(Error), path : String = "")
      # Check for unexpected fields if schema is strict
      if schema.class.responds_to?(:strict?) && schema.class.strict?
        obj.each_key do |key|
          unless schema.class.has_field?(key)
            field_path = path.empty? ? key : "#{path}.#{key}"
            errors << CustomValidationError.new(field_path, "Unexpected field", "unexpected_field")
          end
        end
      end

      # Validate nested objects
      schema.class.fields.each do |field_name, field_def|
        if field_def.type.includes?("Hash") && obj.has_key?(field_name)
          if nested = obj[field_name].as_h?
            # Recursively validate nested objects if they have a schema
            if nested_schema_class = field_def.options["nested_schema"]?
              # Would need to instantiate and validate nested schema here
            end
          end
        end
      end
    end

    # Returns the error `.parse_string` raises for *error*, whose message names
    # the line and the column.
    def self.create_parse_error(json_string : String, error : JSON::ParseException) : MalformedBodyError
      MalformedBodyError.new("Invalid JSON: #{error.message}", cause: error)
    end
  end
end
