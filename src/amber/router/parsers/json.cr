module Amber::Router::Parsers
  module JSON
    # Reads JSON fields from the bounded request body. Invalid encoding or
    # malformed documents raise BadRequest for the request guard to retain.
    def self.parse(request : HTTP::Request) : Types::Params
      json_params = Types::Params.new

      return json_params unless request.body || request.headers["Content-Type"]?
      body = request.read_document_body
      raise Amber::Exceptions::BadRequest.new("The JSON request body is empty.") if body.empty?
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.") unless body.valid_encoding?
      reader = ::JSON::PullParser.new(body)
      if reader.kind.begin_object?
        fields = SubmittedFields.new(reader).values
      elsif reader.kind.begin_array?
        reader.skip
      else
        require_single_scalar(body)
        reader.skip
      end
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.") unless reader.kind.eof?

      # Only an empty object has no projected fields. Even a single digit
      # is a complete JSON value with its own original spelling.
      return json_params if fields && fields.empty?
      json_params["_json"] = body
      fields.each { |key, value| json_params[key] = value } if fields
      json_params
    rescue ::JSON::ParseException
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.")
    end

    # A top-level scalar can advance the pull reader to EOF while another
    # lexical token remains. Require the scalar to occupy the full document.
    # collar: none, Request specs cover a single value and trailing tokens.
    private def self.require_single_scalar(body : String) : Nil
      lexer = ::JSON::Lexer.new(body)
      lexer.next_token
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.") unless lexer.next_token.kind.eof?
    end

    # The legacy field reader accepts arbitrary field names. Project each
    # directly into the string interface without retaining a dynamic JSON tree.
    private struct SubmittedFields
      include ::JSON::Serializable

      @[::JSON::Field(ignore: true)]
      getter values : Types::Params = Types::Params.new

      # The pull parser and the projection builder need the same nesting
      # budget so a valid nested field survives conversion to text.
      protected def on_unknown_json_attribute(pull : ::JSON::PullParser, key : String, key_location : Tuple(Int64, Int64)) : Nil
        if pull.kind.string?
          values[key] = pull.read_string
        else
          values[key] = ::JSON.build do |builder|
            builder.max_nesting = pull.max_nesting
            pull.read_raw(builder)
          end
        end
      end
    end
  end
end
