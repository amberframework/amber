module Amber::Router::Parsers
  module JSON
    # Reads JSON fields from the bounded request body. Invalid encoding or
    # malformed documents raise BadRequest for the request guard to retain.
    def self.parse(request : HTTP::Request) : Types::Params
      json_params = Types::Params.new

      return json_params unless request.body
      body = request.read_document_body
      return json_params if body.empty?
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.") unless body.valid_encoding?
      return json_params unless parsed = ::JSON.parse body

      # Validate short documents too, including a lone opening brace.
      return json_params if body.bytesize <= 2
      json_params["_json"] = body

      if parsed.as_h?
        parsed.as_h.each do |key, value|
          if value.as_s?
            json_params[key.to_s] = value.as_s
          else
            json_params[key.to_s] = value.to_json
          end
        end
      end

      json_params
    rescue ::JSON::ParseException
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.")
    end
  end
end
