require "../json_request_object"

module Amber::Router::Parsers
  module JSON
    def self.parse(request : HTTP::Request)
      json_params = Types::Params.new

      return json_params unless request.body
      body = request.read_document_body
      return json_params if body.empty? || body == "{}" || body == "[]"
      parsed = JSONRequestObject.read(body)
      json_params["_json"] = body
      if fields = parsed.as_h?
        fields.each do |key, value|
          json_params[key] = JSONRequestObject.param_value(value)
        end
      end
      json_params
    rescue ::JSON::ParseException
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request body")
    end
  end
end
