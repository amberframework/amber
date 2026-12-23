require "../json_request_object"

module Amber::Router::Parsers
  module JSON
    # Reads JSON fields from the bounded request body with the nesting limit
    # schema conversion uses (`JSONRequestObject.pull_parser`). Invalid
    # encoding or malformed documents raise BadRequest for the request guard
    # to retain.
    def self.parse(request : HTTP::Request) : Types::Params
      return Types::Params.new unless request.body || request.headers["Content-Type"]?
      body = request.read_document_body
      raise Amber::Exceptions::BadRequest.new("The JSON request body is empty.") if body.empty?
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.") unless body.valid_encoding?
      JSONRequestObject.read(body).to_params
    rescue ::JSON::ParseException
      raise Amber::Exceptions::BadRequest.new("Invalid JSON request document.")
    end
  end
end
