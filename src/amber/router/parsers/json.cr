require "../json_request_object"

module Amber::Router::Parsers
  module JSON
    # Reads request fields with the same nesting limit as schema conversion.
    def self.parse(request : HTTP::Request) : Types::Params
      return Types::Params.new unless request.body
      body = request.read_document_body
      return Types::Params.new unless body.size > 2
      JSONRequestObject.read(body).to_params
    rescue ::JSON::ParseException
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request body")
    end
  end
end
