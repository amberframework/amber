require "json"
require "http"

module Amber::Testing
  # Wraps the result of an HTTP request made through the testing helpers.
  # Provides convenient methods for asserting status codes, parsing JSON,
  # and inspecting response headers and body content.
  class TestResponse
    getter status_code : Int32
    getter body : String
    getter headers : HTTP::Headers

    def initialize(@status_code : Int32, @body : String, @headers : HTTP::Headers)
    end

    # Build a TestResponse from a raw HTTP::Client::Response.
    def self.from_client_response(response : HTTP::Client::Response) : TestResponse
      new(
        status_code: response.status_code,
        body: response.body,
        headers: response.headers
      )
    end

    # Parses the response body into *type*, a type the test names (usually a
    # `JSON::Serializable` struct describing the endpoint's response).
    #
    # Raises `JSON::ParseException` when the body is empty or not JSON, or
    # when a required field is missing or a field has the wrong type; for a
    # `JSON::Serializable` type it is the subclass `JSON::SerializableError`,
    # whose message names the field.
    #
    # ```
    # struct NoteReply
    #   include JSON::Serializable
    #   getter title : String
    # end
    #
    # response.json(NoteReply).title # => "Shopping list"
    # ```
    def json(type : T.class) : T forall T
      type.from_json(body)
    end

    # Returns true if the status code is in the 2xx range.
    def successful? : Bool
      (200..299).includes?(status_code)
    end

    # Returns true if the status code is in the 3xx range.
    def redirect? : Bool
      (300..399).includes?(status_code)
    end

    # Returns true if the status code is in the 4xx range.
    def client_error? : Bool
      (400..499).includes?(status_code)
    end

    # Returns true if the status code is in the 5xx range.
    def server_error? : Bool
      (500..599).includes?(status_code)
    end

    # Returns the value of the Location header if present, nil otherwise.
    # Useful for checking redirect targets.
    def redirect_url : String?
      headers["Location"]?
    end

    # Returns the Content-Type header value if present, nil otherwise.
    def content_type : String?
      headers["Content-Type"]?
    end
  end
end
